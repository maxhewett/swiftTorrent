import SwiftUI
import TorrentKit

struct Inspector: View {
    @Bindable var model: ClientModel
    let item: Item
    @State private var move = false

    var body: some View {
        let torrent = item.transfer
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(item.title).font(.title2.bold()).textSelection(.enabled)
                if let grab = item.grab {
                    Text(item.detail).foregroundStyle(.secondary)
                    ForEach(grab.ids.keys.sorted(), id: \.self) { key in
                        LabeledContent(key.uppercased(), value: grab.ids[key] ?? "")
                    }
                }
                if torrent.error != 0 { Text(torrent.errorString).foregroundStyle(.orange) }
                Divider()
                Picker("Category", selection: Binding(get: { item.kind }, set: { next in
                    model.command(.category(next.rawValue, existing: torrent.labels), item: item)
                })) {
                    ForEach(LibraryKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledContent("Size", value: bytes(torrent.sizeWhenDone))
                LabeledContent("Peers", value: String(torrent.peersConnected))
                LabeledContent("Ratio", value: torrent.uploadRatio < 0 ? "—" : String(format: "%.2f", torrent.uploadRatio))
                Toggle("Boost priority", isOn: Binding(get: { torrent.bandwidthPriority > 0 }, set: {
                    model.command(.boost($0), item: item)
                }))
                Divider()
                Text(torrent.name).font(.callout).textSelection(.enabled)
                Button(torrent.downloadDir, systemImage: "folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: torrent.downloadDir))
                }.buttonStyle(.link).lineLimit(2).truncationMode(.middle)
                if model.destination(item).isEmpty {
                    SettingsLink { Text("Choose library folders…") }
                } else {
                    HStack {
                        Button("Copy Media") { model.organize(item, move: false) }
                        Button("Move Torrent…") { move = true }
                    }.disabled(!torrent.complete || model.isOrganizing)
                }
                Divider()
                DisclosureGroup("Files", isExpanded: $model.showingFiles) {
                    LazyVStack(spacing: 10) {
                        if model.files.isEmpty { Text("Waiting for metadata").foregroundStyle(.secondary) }
                        ForEach(model.files) { file in
                            HStack {
                                Toggle(file.name, isOn: Binding(get: { file.wanted }, set: {
                                    model.command(.wanted([file.id], $0), item: item)
                                })).lineLimit(2).truncationMode(.middle)
                                Spacer()
                                Text(bytes(file.length)).foregroundStyle(.secondary)
                                Button("Prioritize", systemImage: file.priority > 0 ? "star.fill" : "star") {
                                    model.command(.priority([file.id], file.priority <= 0), item: item)
                                }.labelsHidden().disabled(!file.wanted)
                            }.font(.caption)
                        }
                    }.padding(.top, 8)
                }.onChange(of: model.showingFiles) {
                    if model.showingFiles { Task { await model.loadFiles() } }
                }
                Text(item.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 260)
        .confirmationDialog("Move the entire download to the library? This changes its path in Transmission and may affect *arr imports.", isPresented: $move) {
            Button("Move Torrent") { model.organize(item, move: true) }
        }
    }
}

struct AddView: View {
    @Bindable var model: ClientModel
    @Environment(\.dismiss) private var dismiss
    @State private var category = ""
    @State private var paused = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Add Torrent").font(.title2.bold())
            TextField("Magnet link", text: $model.addInput)
            Picker("Category", selection: $category) {
                Text("Automatic").tag("")
                ForEach(LibraryKind.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }.pickerStyle(.segmented)
            Toggle("Start paused", isOn: $paused)
            Text(model.downloadPath).font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
            HStack {
                Button("Choose File…") {
                    let panel = NSOpenPanel()
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { model.add(.torrent(try Data(contentsOf: url)), category: category, paused: paused) }
                    catch { model.error = error.localizedDescription }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    model.add(.magnet(model.addInput.trimmingCharacters(in: .whitespacesAndNewlines)), category: category, paused: paused)
                }.disabled(!model.online || model.addInput.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 480)
    }
}

struct Preferences: View {
    @Bindable var model: ClientModel
    @Environment(\.dismiss) private var dismiss
    @State private var downloads = ""
    @State private var limit = 5
    @State private var ratio = 0.0
    @State private var movies = ""
    @State private var shows = ""
    @State private var automatic = false

    var body: some View {
        Form {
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
            Section("Sonarr & Radarr") {
                LabeledContent("Transmission", value: "127.0.0.1  ·  19091")
                LabeledContent("Username", value: "swiftTorrent")
                Button("Copy RPC Password") {
                    if let password = model.engine?.password {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(password, forType: .string)
                    }
                }
                LabeledContent("On Grab", value: "http://127.0.0.1:18180/api/arr/grab")
                HStack {
                    Button("Show Scripts") {
                        if let folder = Bundle.main.resourceURL?.appendingPathComponent("ArrScripts") { NSWorkspace.shared.open(folder) }
                    }
                    Link("Open Web UI", destination: URL(string: "http://127.0.0.1:19091/transmission/web/")!)
                }
            }
            Button("Apply") {
                model.applySettings(downloads: downloads, limit: limit, ratio: ratio, movies: movies, shows: shows, automatic: automatic)
                dismiss()
            }.disabled(!model.online || downloads.isEmpty || ratio < 0).keyboardShortcut(.defaultAction)
        }.textSelection(.enabled).formStyle(.grouped).frame(width: 540, height: 650)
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
