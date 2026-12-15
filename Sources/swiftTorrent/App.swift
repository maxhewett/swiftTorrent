import SwiftUI
import TorrentKit

@main struct Client: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = ClientModel.shared
    var body: some Scene {
        Window("swiftTorrent", id: "main") {
            QueueView(model: model)
                .frame(minWidth: 900, minHeight: 520)
                .onOpenURL { model.open($0) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if model.online { model.wake() }
                }
        }
        .defaultSize(width: 1140, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Torrent…") { model.showingAdd = true }.keyboardShortcut("n")
            }
        }
        Settings { Preferences(model: model) }
    }
}

struct QueueView: View {
    @Bindable var model: ClientModel
    @State private var category: LibraryKind?
    @State private var search = ""
    @State private var confirmRemove = false
    @AppStorage("queueOrder") private var order = Item.Order.activity

    private var rows: [Item] {
        Item.sorted(model.items.filter { item in
            (category == nil || item.kind == category) &&
                (search.isEmpty || item.title.localizedCaseInsensitiveContains(search) ||
                 item.transfer.name.localizedCaseInsensitiveContains(search))
        }, by: order)
    }

    var body: some View {
        NavigationSplitView {
            List {
                Section("Library") {
                    filter(nil, "All Transfers", "square.stack.3d.up")
                    filter(.movie, "Movies", "film")
                    filter(.tv, "TV Shows", "tv")
                    filter(.other, "Other", "tray")
                }
            }
            .navigationSplitViewColumnWidth(min: 165, ideal: 185, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 9) {
                    Label(rate(model.items.reduce(0) { $0 + $1.transfer.rateDownload }), systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(.blue)
                    Label(rate(model.items.reduce(0) { $0 + $1.transfer.rateUpload }), systemImage: "arrow.up.circle.fill")
                        .foregroundStyle(.green)
                    Text(model.online ? model.connection : "Connecting…").font(.caption).foregroundStyle(.secondary)
                }.monospacedDigit().frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        } content: {
            let visible = rows
            List(visible, selection: $model.selected) { item in
                QueueRow(item: item).equatable().tag(item.id)
                    .contextMenu {
                        Button(item.transfer.status == 0 ? "Resume" : "Pause") {
                            model.command(item.transfer.status == 0 ? .start : .stop, item: item)
                        }
                        Button(item.transfer.bandwidthPriority > 0 ? "Normal Priority" : "Boost") {
                            model.command(.boost(item.transfer.bandwidthPriority <= 0), item: item)
                        }
                        Button("Show Download Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: item.transfer.downloadDir)) }
                    }
            }
            .listStyle(.inset)
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label(model.online ? "No transfers" : model.connection, systemImage: "arrow.down.to.line.compact")
                    } description: {
                        Text(model.online ? "Add a magnet or torrent file, or connect Sonarr and Radarr." : "Waiting for the local engine.")
                    } actions: {
                        if model.online {
                            Button("Add Torrent…") { model.showingAdd = true }.buttonStyle(.borderedProminent)
                        } else if model.engine == nil {
                            Button("Retry") { Task { await model.launch() } }
                        }
                    }
                }
            }
            .navigationTitle(category?.title ?? "All Transfers")
            .navigationSplitViewColumnWidth(min: 390, ideal: 560)
            .searchable(text: $search, prompt: "Filter transfers")
            .safeAreaInset(edge: .bottom) {
                if let message = model.message {
                    HStack {
                        Text(message).lineLimit(2)
                        Spacer()
                        Button("Dismiss", systemImage: "xmark") { model.message = nil }.labelsHidden().buttonStyle(.plain)
                    }.font(.callout).padding(10).background(.bar)
                }
            }
        } detail: {
            if let item = model.current {
                Inspector(model: model, item: item).id(item.id)
            } else {
                ContentUnavailableView("Select a transfer", systemImage: "sidebar.right",
                    description: Text("View files, category and library actions."))
            }
        }
        .onChange(of: category) { model.selected = nil }
        .onChange(of: model.selected) { model.files = []; model.showingFiles = false }
        .toolbar {
            ToolbarItemGroup {
                Button("Add", systemImage: "plus") { model.showingAdd = true }.disabled(!model.online)
                Button(model.current?.transfer.status == 0 ? "Resume" : "Pause",
                       systemImage: model.current?.transfer.status == 0 ? "play" : "pause") {
                    if let item = model.current { model.command(item.transfer.status == 0 ? .start : .stop, item: item) }
                }.disabled(model.current == nil)
                Button("Remove", systemImage: "minus") { confirmRemove = true }.disabled(model.current == nil)
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Order", selection: $order) {
                        ForEach(Item.Order.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }
                SettingsLink { Label("Settings", systemImage: "gearshape") }
            }
        }
        .confirmationDialog("Remove this transfer and keep its files?", isPresented: $confirmRemove) {
            Button("Remove Transfer", role: .destructive) {
                if let item = model.current { model.command(.remove, item: item) }
            }
        }
        .sheet(isPresented: $model.showingAdd) { AddView(model: model) }
        .alert("swiftTorrent", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private func filter(_ kind: LibraryKind?, _ title: String, _ icon: String) -> some View {
        Button { category = kind } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text("\(model.items.filter { kind == nil || $0.kind == kind }.count)").foregroundStyle(.secondary)
            }.contentShape(Rectangle()).padding(.vertical, 5)
        }.buttonStyle(.plain).listRowBackground(category == kind ? Color.accentColor.opacity(0.16) : Color.clear)
    }
}

func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
func rate(_ value: Int64) -> String { bytes(value) + "/s" }

struct QueueRow: View, Equatable {
    let item: Item
    var body: some View {
        let t = item.transfer
        HStack(spacing: 12) {
            Image(systemName: item.kind == .tv ? "tv" : item.kind == .movie ? "film" : "doc")
                .font(.title2).foregroundStyle(.secondary).frame(width: 32)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if t.bandwidthPriority > 0 { Image(systemName: "bolt.fill").foregroundStyle(.orange) }
                    Text(item.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(t.percentDone, format: .percent.precision(.fractionLength(1))).monospacedDigit()
                }
                ProgressView(value: t.percentDone).tint(t.complete ? .green : .accentColor)
                HStack {
                    Text(t.state)
                    if !item.detail.isEmpty { Text(item.detail).lineLimit(1) }
                    Spacer()
                    Text(t.active ? "↓ \(rate(t.rateDownload))  ↑ \(rate(t.rateUpload))" : bytes(t.sizeWhenDone))
                }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }.padding(.vertical, 8)
    }
}
