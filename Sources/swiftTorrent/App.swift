import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

@main struct Client: App {
    #if canImport(Sparkle)
    @StateObject private var updater = AppUpdater()
    #endif
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = ClientModel.shared
    var body: some Scene {
        Window("swiftTorrent", id: "main") {
            QueueView(model: model)
                .frame(minWidth: 900, minHeight: 540)
                .modifier(WindowChrome())
                .onOpenURL { model.open($0) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if model.online { model.wake() }
                    Task { await model.sab.refresh() }
                }
        }
        .defaultLaunchBehavior(.presented)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1160, height: 740)
        .commands {
            #if canImport(Sparkle)
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                Picker("Update Channel", selection: Binding(get: { updater.selectedChannel }, set: updater.setUpdateChannel)) {
                    ForEach(AppUpdater.UpdateChannel.allCases) { channel in Text(channel.label).tag(channel) }
                }.pickerStyle(.menu)
            }
            #endif
            CommandGroup(after: .windowArrangement) {
                Button("Open Web UI") { model.web.open() }.disabled(!model.web.ready)
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Torrent…") { model.showingAdd = true }.keyboardShortcut("n")
                if model.sab.base != nil {
                    Button("Add NZB…") { model.sab.chooseFile() }.keyboardShortcut("n", modifiers: [.command, .shift])
                        .disabled(model.sab.busy)
                    Button("Refresh Transfers") {
                        model.wake()
                        Task { await model.sab.refresh() }
                    }.keyboardShortcut("r")
                }
            }
        }
        Settings {
            Preferences(model: model)
                .modifier(WindowChrome())
                .frame(width: 766, height: 554)
        }
        .windowStyle(.hiddenTitleBar)
    }
}

struct QueueView: View {
    @Bindable var model: ClientModel
    @AppStorage("queueMode") private var mode = QueueMode.list
    @MotionPreference private var reduceMotion
    @Environment(\.openSettings) private var openSettings
    @State private var filter = TransferFilter()
    @State private var expansion = Expansion()
    @State private var removal: Item?
    @State private var inspect = true
    @State private var dropping = false
    @FocusState private var searching: Bool
    @FocusState private var queueFocused: Bool
    @AppStorage("queueOrder") private var order = Item.Order.activity

    private var rows: [Item] {
        Item.sorted(model.items.filter(filter.matches), by: order)
    }

    var body: some View {
        let sab = model.sab
        let lookup = model.lookup
        HStack(spacing: 0) {
            Sidebar(model: model, filter: $filter) {
                if expansion.series != nil {
                    model.selected = nil
                    expansion.series = nil
                }
            }
            Divider()
            if model.showOrganiser {
                OrganiseView(model: model)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 16)))
            } else { transfers }
        }.background(Color(nsColor: .textBackgroundColor)).tint(.ocean)
        .task(id: sab.connectionID) { await sab.observeQueue() }
        .task(id: sab.snapshot) { await model.reloadSAB() }
        .task(id: lookup) { await model.matchQueue(lookup) }
        .onChange(of: sab.connectionID) {
            if removal?.transfer.job != nil { removal = nil }
            filter.source = nil
        }
        .alert("SABnzbd", isPresented: Binding(get: { sab.actionError != nil }, set: { if !$0 { sab.actionError = nil } })) {
            Button("OK") { sab.actionError = nil }
        } message: { Text(sab.actionError ?? "") }
        .sheet(isPresented: $model.showingAdd) { AddView(model: model) }
        .alert("swiftTorrent", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var transfers: some View {
        let visible = rows
        let entries = QueueEntry.grouped(visible)
        let selection = model.current
        return VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                if visible.isEmpty {
                    empty
                } else {
                    Group {
                        if mode == .gallery {
                            PosterGallery(entries: entries, expansion: $expansion, model: model, select: select,
                                          remove: { removal = $0 })
                        } else {
                            queue(entries)
                        }
                    }.animation(reduceMotion ? nil : .spring(duration: 0.37, bounce: 0.12), value: mode)
                }
                if inspect, let item = selection {
                    Divider()
                    Inspector(model: model, item: item, close: { inspect = false },
                              remove: { removal = item })
                        .frame(width: 310).id(item.id)
                        .transition(reduceMotion ? .identity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : .settle, value: inspect && selection != nil)
            if let message = model.message {
                Divider()
                HStack {
                    Text(message).lineLimit(2)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { model.message = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                }.font(.callout).padding(10).background(.bar)
            }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.ocean, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(Color.ocean.opacity(0.08)).padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            if urls.count == 1, let url = urls.first, url.scheme?.lowercased() == "magnet" {
                model.open(url)
                return true
            }
            if urls.count == 1, let url = urls.first, url.isFileURL, url.pathExtension.lowercased() == "nzb",
               model.sab.base != nil, !model.sab.busy {
                model.sab.run(.upload(url))
                return true
            }
            let torrents = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "torrent" }
            for url in torrents { model.open(url) }
            return !torrents.isEmpty
        } isTargeted: { dropping = $0 }
        .onChange(of: visible.map(\.id), initial: true) { _, ids in
            if let key = model.selected, !ids.contains(key) { model.selected = nil }
        }
        .onChange(of: entries.map(\.id), initial: true) {
            expansion.sync(selection: model.selected, entries: entries)
        }
        .onChange(of: model.selected) {
            if let selected = model.selected, model.items.contains(where: { $0.id == selected }),
               !visible.contains(where: { $0.id == selected }) { filter = TransferFilter() }
            if model.selected != nil { inspect = true }
            withAnimation(reduceMotion ? nil : .settle) {
                expansion.sync(selection: model.selected, entries: entries)
            }
        }
        .onChange(of: model.showingFiles) { if model.showingFiles { inspect = true } }
        .onChange(of: inspect) { if !inspect { model.showingFiles = false } }
        .confirmationDialog("Remove this transfer and keep its files?",
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            presenting: removal) { item in
            Button("Remove Transfer", role: .destructive) { model.command(.remove, item: item) }
        } message: { item in
            Text("\(item.transfer.sourceName) · \(item.transfer.name)")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(filter.category?.title ?? "Transfers").font(.system(size: 22, weight: .bold)).lineLimit(1)
                TransferFilters(model: model, filter: $filter)
            }.layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Button("Find", systemImage: "magnifyingglass") { searching = true }
                    .labelStyle(.iconOnly).keyboardShortcut("f").buttonStyle(.plain)
                TextField("Search transfers", text: $filter.search)
                    .textFieldStyle(.plain).focused($searching)
                    .onExitCommand { filter.search = ""; searching = false }
                if !filter.search.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { filter.search = "" }.labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            .foregroundStyle(.primary).padding(.horizontal, 10)
            .frame(minWidth: 126, idealWidth: 210, maxWidth: 230, minHeight: 31)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(searching ? Color.oceanInk : .clear))
            ModeSwitch(mode: $mode)
            Menu {
                Picker("Sort by", selection: $order) {
                    ForEach(Item.Order.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
            } label: { Image(systemName: "arrow.up.arrow.down").frame(width: 22, height: 30) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Sort by \(order.rawValue)")
            Button { inspect.toggle() } label: {
                Label("Transfer details", systemImage: "sidebar.right").frame(width: 24, height: 30).contentShape(Rectangle())
            }
                .keyboardShortcut("i").labelStyle(.iconOnly).buttonStyle(.plain)
                .foregroundStyle(inspect && model.selected != nil ? Color.oceanInk : .supporting)
                .disabled(model.selected == nil).help(model.selected == nil ? "Select a transfer to see details" : inspect ? "Hide transfer details" : "Show transfer details")
            if model.sab.base != nil {
                Menu {
                    Button("Add Torrent…") { model.showingAdd = true }.disabled(!model.online)
                    Button("Add NZB…") { model.sab.chooseFile() }.disabled(model.sab.busy)
                } label: { addLabel("Add", menu: true) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            } else {
                Button { model.showingAdd = true } label: { addLabel("Add Torrent") }
                    .buttonStyle(.plain).disabled(!model.online)
            }
        }.padding(.horizontal, 24).frame(height: 74).background(WindowDragGestureArea())
    }

    private func addLabel(_ title: String, menu: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "plus")
            Text(title)
            if menu { Image(systemName: "chevron.down").font(.caption.bold()) }
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 13).frame(height: 32)
        .foregroundStyle(.white).background(Color.actionFill.gradient, in: RoundedRectangle(cornerRadius: 9))
    }

    private func queue(_ entries: [QueueEntry]) -> some View {
        GeometryReader { proxy in
            let layout = Columns(width: proxy.size.width)
            VStack(spacing: 0) {
                layout.header(order: $order)
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(entries) { entry in
                                switch entry {
                                case .transfer(let item):
                                    QueueRow(item: item, columns: layout, selected: model.selected == item.id, model: model)
                                        .equatable().id("transfer:" + item.id)
                                        .onTapGesture { select(item) }
                                        .accessibilityAction { select(item) }
                                        .contextMenu { TransferMenu(item: item, model: model, remove: { removal = $0 }) }
                                case .series(let show):
                                    SeriesHeader(series: show, model: model, expanded: expansion.series == show.id,
                                                 width: layout.width, gallery: false) {
                                        queueFocused = true
                                        withAnimation(reduceMotion ? nil : .settle) {
                                            expansion.toggle(show.id, model: model)
                                        }
                                    }
                                    .background(expansion.series == show.id ? Color.ocean.opacity(0.085) : .clear)
                                    if expansion.series == show.id {
                                        EpisodeList(show: show, expansion: $expansion, model: model,
                                                    width: layout.width, select: select, remove: { removal = $0 })
                                            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -12)))
                                        Divider().padding(.bottom, 6)
                                    }
                                }
                            }
                        }
                    }
                    .focusable().focused($queueFocused).focusEffectDisabled()
                    .onAppear { if let id = model.selected { reveal(id, entries: entries, scroll: scroll) } }
                    .onMoveCommand { direction in moveSelection(direction, entries: entries, scroll: scroll) }
                    .onDeleteCommand { removal = model.current }
                }
            }
        }
    }

    private func select(_ item: Item) {
        if mode == .list { queueFocused = true }
        model.selected = item.id
        inspect = true
    }

    private func moveSelection(_ direction: MoveCommandDirection, entries: [QueueEntry], scroll: ScrollViewProxy) {
        guard direction == .down || direction == .up else { return }
        let ids = entries.flatMap { entry -> [String] in
            switch entry {
            case .transfer(let item): return [item.id]
            case .series(let show):
                guard expansion.series == show.id else { return [] }
                return show.seasons.filter { !expansion.collapsed.contains($0.id) }.flatMap { $0.items.map(\.id) }
            }
        }
        guard !ids.isEmpty else { return }
        let step = direction == .down ? 1 : -1
        let index = model.selected.flatMap { ids.firstIndex(of: $0) }.map { $0 + step } ?? 0
        let id = ids[min(ids.count - 1, max(0, index))]
        model.selected = id
        reveal(id, entries: entries, scroll: scroll)
    }

    // An item can become an episode or stand alone after grouping or filtering.
    // Distinct scroll IDs keep SwiftUI from reusing the other row's layout.
    private func reveal(_ id: String, entries: [QueueEntry], scroll: ScrollViewProxy) {
        let standalone = entries.contains { $0.id == id }
        scroll.scrollTo((standalone ? "transfer:" : "episode:") + id)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            if !model.online {
                Image(systemName: "network.slash").font(.largeTitle).foregroundStyle(Color.supporting)
                Text(model.connection).font(.title2.bold())
                if model.engine == nil { Button("Retry") { Task { await model.launch() } } }
            } else if model.items.isEmpty {
                ZStack {
                    Cover(key: 1, width: 70).rotationEffect(.degrees(-18)).offset(x: -54, y: 8)
                    Cover(key: 3, width: 70).rotationEffect(.degrees(18)).offset(x: 54, y: 8)
                    Cover(key: 0, width: 82)
                }.padding(.bottom, 22)
                Text("Your queue is empty").font(.system(size: 23, weight: .bold))
                Text(model.sab.base == nil ? "Drop a .torrent file here or add a magnet link." : "Drop a .torrent or .nzb file here or add a magnet link.").foregroundStyle(Color.supporting)
                Button("Add Torrent…") { model.showingAdd = true }
                    .controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 10)
                Button("Connect Sonarr or Radarr") {
                    model.preferences = .artwork
                    openSettings()
                }.buttonStyle(.link)
            } else {
                Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(Color.supporting)
                Text("No matching transfers").font(.title2.bold())
                Button("Clear Filters and Search") { filter = TransferFilter() }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WindowDragGestureArea: View {
    var body: some View { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
}

private struct TransferFilters: View {
    let model: ClientModel
    @Binding var filter: TransferFilter

    private var active: Bool { filter.activity != .all || filter.source != nil }
    private var title: String {
        let parts = [filter.activity == .all ? nil : filter.activity.rawValue, filter.source?.rawValue]
        return active ? parts.compactMap { $0 }.joined(separator: " · ") : "Filter"
    }

    var body: some View {
        HStack(spacing: 5) {
            Menu {
                Section("Activity") {
                    ForEach(QueueActivity.allCases, id: \.self) { activity in
                        let count = model.items.count { filter.matchesCategory($0) && filter.matchesSource($0) && activity.matches($0) }
                        let name = activity == .all ? "All activity" : activity.rawValue
                        Button {
                            filter.activity = activity
                        } label: {
                            Label("\(name)  ·  \(count)", systemImage: filter.activity == activity ? "checkmark" : activity.icon)
                        }
                    }
                }
                if model.sab.base != nil || model.sab.snapshot != nil || filter.source != nil {
                    Section("Source") {
                        Picker("Source", selection: $filter.source) {
                            Text("All sources").tag(nil as TransferFilter.Source?)
                            Text("Torrent").tag(TransferFilter.Source.torrent as TransferFilter.Source?)
                            Text("Usenet").tag(TransferFilter.Source.usenet as TransferFilter.Source?)
                        }.pickerStyle(.inline)
                    }
                }
                if model.sab.base != nil || model.sab.problem != nil || model.sab.snapshot != nil {
                    Divider()
                    ServerMenu(model: model)
                }
            } label: {
                Label(title, systemImage: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .foregroundStyle(Color.oceanInk).font(.callout.weight(.medium)).lineLimit(1)
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Filter transfers and manage the Usenet queue").accessibilityLabel("Filter transfers")
            if model.sab.problem != nil || model.sab.snapshot?.paused == true {
                ServerMenu(model: model)
                    .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(.orange).help(model.sab.problem ?? "Usenet queue paused")
            }
            if active {
                Button("Clear filters", systemImage: "xmark.circle.fill") {
                    filter.activity = .all
                    filter.source = nil
                }.buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(Color.supporting).help("Clear filters")
            }
        }
    }
}

/// Both windows draw their own header. Let AppKit lay out the traffic lights
/// with the same insets as a unified Mac toolbar, including in full screen.
private struct WindowChrome: ViewModifier {
    func body(content: Content) -> some View {
        content.background(ChromeHost()).ignoresSafeArea(.container, edges: .top)
    }

    private struct ChromeHost: NSViewRepresentable {
        class Host: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let window else { return }
                Task { @MainActor [weak window] in
                    guard let window else { return }
                    Self.configure(window)
                }
            }

            private static func configure(_ window: NSWindow) {
                window.styleMask.insert(.fullSizeContentView)
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .none
                window.toolbarStyle = .unified
                if window.toolbar == nil {
                    window.toolbar = NSToolbar(identifier: "swiftTorrent.Chrome")
                }
            }
        }
        func makeNSView(context: Context) -> Host { Host() }
        func updateNSView(_ view: Host, context: Context) {}
    }
}
