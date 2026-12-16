import AppKit
import SwiftUI
import Observation
import TorrentKit

@MainActor @Observable
final class ClientModel {
    static let shared = ClientModel()
    private let isolated = CommandLine.arguments.contains("--isolated")
    let artwork = Artwork()
    let sab = SABModel()
    var showingSAB = false
    var preferences = Preferences.Page.transfers
    var rpcPort: Int { isolated ? 29091 : 19091 }
    var grabPort: UInt16 { isolated ? 28180 : 18180 }
    private(set) var items: [Item] = []
    private var torrentItems: [Item] = []
    private var usenetItems: [Item] = []
    private var queueMatches: [String: Grab] = [:]
    @ObservationIgnored private var matchOrigin: Lookup?
    private(set) var samples = [Bandwidth()]
    private var lastSample = ContinuousClock.now - .seconds(2)
    private(set) var connection = "Starting engine…"
    private(set) var online = false
    private(set) var engine: Daemon?
    private var profileWindow: NSWindow?
    private var library: Library?
    private var server: GrabServer?
    private var timer: Task<Void, Never>?
    private var busy = false
    private var deferredFiles: [URL] = []
    private var pending = false
    private var shuttingDown = false
    private var commandsInFlight = 0
    private var attempted = Set<String>()
    private var organizing = Set<String>()
    var error: String?
    var message: String?
    var selected: String?
    var files: [PayloadFile] = []
    var showingFiles = false
    var addInput = ""
    var showingAdd = false
    var downloadPath = ""
    var limit = 5
    var seedRatio = 0.0
    var movies = UserDefaults.standard.string(forKey: "movies") ?? ""
    var shows = UserDefaults.standard.string(forKey: "shows") ?? ""
    var autoCopy = UserDefaults.standard.bool(forKey: "autoCopy")
    var current: Item? { items.first { $0.id == selected } }
    var isOrganizing: Bool { selected.map(organizing.contains) ?? false }

    // The presentation layer joins independent snapshots. Only actual torrent
    // grabs reach automatic file organization in refresh().
    private func publish() {
        var combined = torrentItems + usenetItems
        if !queueMatches.isEmpty {
            for index in combined.indices where combined[index].grab == nil {
                let item = combined[index]
                if let match = queueMatches[item.id] {
                    if items.indices.contains(index), items[index].transfer == item.transfer, items[index].grab == match {
                        combined[index] = items[index]
                    } else {
                        combined[index] = Item(item.transfer, grab: match)
                    }
                }
            }
        }
        if combined != items {
            items = combined
            if current == nil { selected = nil }
        }
    }

    func reloadSAB() async {
        guard let snapshot = sab.snapshot else {
            usenetItems = []
            publish()
            return
        }
        let next = await library?.usenetItems(snapshot) ?? snapshot.transfers.map { Item($0, grab: nil) }
        guard !Task.isCancelled, snapshot == sab.snapshot else { return }
        usenetItems = next
        publish()
    }

    struct Lookup: Equatable {
        let server: UUID
        let stores: [ObjectIdentifier]
        let jobs: Set<String>
    }

    var lookup: Lookup {
        Lookup(server: sab.connectionID,
               stores: MediaService.allCases.compactMap { artwork.connections[$0].map { ObjectIdentifier($0.store) } },
               jobs: Set(usenetItems.lazy.filter { $0.grab == nil }.map(\.id))
                   .union(torrentItems.lazy.filter { $0.grab == nil && $0.kind != .other }.map(\.id)))
    }

    func matchQueue(_ request: Lookup) async {
        guard !Task.isCancelled else { return }
        if matchOrigin?.stores != request.stores || matchOrigin?.server != request.server {
            queueMatches = [:]
            publish()
        }
        matchOrigin = request
        queueMatches = queueMatches.filter { request.jobs.contains($0.key) }
        guard !request.jobs.isEmpty, !request.stores.isEmpty else { return }
        // Queue records can arrive later than SAB's first update. Coalesce all
        // unmatched jobs into the same cached reads used by the poster pipeline.
        for attempt in 0...2 {
            guard !Task.isCancelled, queueMatches.count < request.jobs.count else { return }
            if NSApp.occlusionState.contains(.visible) || attempt == 0 {
                let sonarr = artwork.connections[.sonarr]?.store
                let radarr = artwork.connections[.radarr]?.store
                async let shows = try? sonarr?.queueMetadata()
                async let films = try? radarr?.queueMetadata()
                let records = await (shows ?? [:]).merging(films ?? [:]) { existing, _ in existing }
                guard !Task.isCancelled, lookup == request else { return }
                let matches = records.filter { request.jobs.contains($0.key) }
                if matches.contains(where: { queueMatches[$0.key] != $0.value }) {
                    queueMatches.merge(matches) { _, new in new }
                    publish()
                }
            }
            guard attempt < 2, queueMatches.count < request.jobs.count else { return }
            do { try await Task.sleep(for: .seconds(61)) } catch { return }
        }
    }

    func canControl(_ item: Item) -> Bool {
        guard let job = item.transfer.job else { return online }
        return sab.canControl(job)
    }

    func launch() async {
        guard engine == nil, !shuttingDown else { return }
        do {
            let binary = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("transmission-daemon")
            let scratch = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
            let root = isolated ? scratch.appendingPathComponent("swiftTorrent-\(ProcessInfo.processInfo.processIdentifier)") :
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("swiftTorrent Next")
            #if DEBUG
            let fallback = URL(fileURLWithPath: ".build/engine/MacOS/transmission-daemon")
            let executable = FileManager.default.isExecutableFile(atPath: binary.path) ? binary : fallback
            #else
            let executable = binary
            #endif
            if isolated { autoCopy = false; movies = ""; shows = "" }
            Task { await artwork.restore(scratch: isolated ? root : nil) }
            let daemon = try Daemon(root: root, binary: executable, port: rpcPort, offline: isolated)
            engine = daemon
            let storage = try Library(root: root)
            library = storage
            if sab.snapshot != nil { await reloadSAB() }
            let info = try await daemon.start()
            guard !shuttingDown else { await daemon.stop(); return }
            downloadPath = info.downloadDir
            limit = info.downloadQueueSize
            seedRatio = info.seedRatioLimited ? info.seedRatioLimit : 0
            connection = "Transmission " + String(info.version.prefix(while: { $0 != " " }))
            online = true
            if isolated {
                // Profile the visible queue even when another build is open.
                if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    profileWindow = window
                } else {
                    // A second process launched from the CLI can lack a restored scene.
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 740),
                                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = NSHostingView(rootView: QueueView(model: self))
                    window.center()
                    profileWindow = window
                }
                profileWindow?.title = "swiftTorrent • Isolated test"
                profileWindow?.makeKeyAndOrderFront(nil)
                NSApp.activate()
            }
            for file in deferredFiles { open(file) }
            deferredFiles.removeAll()
            do {
                server = try GrabServer(port: grabPort, onError: { [weak self] detail in
                    Task { @MainActor in self?.error = "Grab callback unavailable. " + detail }
                }, receive: { [weak self] grab in
                    try await storage.record(grab)
                    if grab.hash.hasPrefix("sabnzbd_nzo_") { await self?.reloadSAB() }
                    else { await self?.refresh() }
                })
            } catch { self.error = "Grab callback unavailable. " + error.localizedDescription }
            await refresh()
        } catch {
            connection = "Engine unavailable"
            self.error = error.localizedDescription
            engine = nil
        }
    }

    func shutdown() async {
        shuttingDown = true
        timer?.cancel()
        server?.stop()
        for _ in 0..<80 where commandsInFlight > 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        await engine?.stop()
    }

    func refresh() async {
        guard !shuttingDown, let engine, let library else { return }
        if busy { pending = true; return }
        busy = true
        timer?.cancel()
        do {
            let transfers = try await engine.rpc.transfers()
            // Reuse the queue snapshot. Rapid actions do not advance the graph.
            if lastSample.duration(to: .now) >= .seconds(1) {
                lastSample = .now
                let rates = transfers.reduce(into: Bandwidth(down: sab.problem == nil ? sab.snapshot?.bytesPerSecond ?? 0 : 0)) { total, transfer in
                    total.down += transfer.rateDownload
                    total.up += transfer.rateUpload
                }
                if rates != Bandwidth() || samples.contains(where: { $0 != Bandwidth() }) {
                    samples = Array(samples.suffix(29)) + [rates]
                }
            }
            let incoming = await library.items(transfers)
            if incoming != torrentItems {
                torrentItems = incoming
                publish()
            }
            if !online { online = true; message = nil }
            if showingFiles { await loadFiles() }
            if autoCopy {
                for item in incoming where item.transfer.complete && item.grab != nil && !attempted.contains(item.id) {
                    guard !destination(item).isEmpty else { continue }
                    attempted.insert(item.id)
                    if !(await library.isOrganized(item.id)) { organize(item, move: false) }
                }
            }
        } catch {
            online = false
            if !shuttingDown {
                message = "Engine unavailable. Retrying…"
                if engine.exited { _ = try? await engine.start() }
            }
        }
        busy = false
        guard !shuttingDown else { return }
        let visible = NSApp.occlusionState.contains(.visible)
        if isolated {
            let matched = items.count { $0.transfer.job != nil && $0.grab != nil }
            let line = "Profile refresh: \(items.count) rows, visible=\(visible), online=\(online), SAB matches=\(matched)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        let seconds = pending ? 0 : !online ? 10 : !visible ? 12 : torrentItems.contains { $0.transfer.active } ? 2 : 6
        pending = false
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.wake()
        }
    }

    // The in-flight RPC must outlive the timer that woke it.
    func wake() { Task { await refresh() } }

    func loadFiles() async {
        guard let item = current, item.transfer.job == nil, let id = selected, let api = engine?.rpc else { return }
        do {
            let next = try await api.files(id)
            if id == selected && next != files { files = next }
        } catch { self.error = error.localizedDescription }
    }

    func run(_ work: @escaping @MainActor (Transmission) async throws -> Void) {
        guard let api = engine?.rpc, online, !shuttingDown else {
            error = "Wait for the engine to connect, then try again."
            return
        }
        commandsInFlight += 1
        Task {
            defer { commandsInFlight -= 1 }
            do {
                try await work(api)
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }

    func command(_ action: Command, item: Item) {
        if let job = item.transfer.job {
            guard sab.canControl(job) else { return }
            switch action {
            case .start: sab.run(.resume(job))
            case .stop: sab.run(.pause(job))
            case .remove: sab.run(.remove(job))
            case .boost(let high): sab.run(.priority(job, high ? .high : .normal))
            default: break
            }
            return
        }
        run { try await $0.perform(action, on: [item.id]) }
    }

    func add(_ source: Transmission.Source, category: String? = nil, paused: Bool = false) {
        run { api in
            let key = try await api.add(source, category: category, paused: paused)
            self.selected = key
            self.addInput = ""
            self.showingAdd = false
        }
    }

    func open(_ url: URL) {
        if url.isFileURL && url.pathExtension.lowercased() == "torrent" {
            guard online else { deferredFiles.append(url); return }
            do { add(.torrent(try Data(contentsOf: url))) }
            catch { self.error = error.localizedDescription }
        } else if url.scheme?.lowercased() == "magnet" {
            addInput = url.absoluteString
            showingAdd = true
        }
    }

    func applySettings(_ draft: TransferSettings) async throws {
        guard let api = engine?.rpc, online, !shuttingDown else { throw Failure("Waiting for the transfer engine.") }
        guard let ratio = draft.ratio, draft.canSave else { throw Failure("Check the folder and seed ratio.") }
        commandsInFlight += 1
        defer { commandsInFlight -= 1 }
        if downloadPath != draft.downloads || limit != draft.limit || seedRatio != ratio {
            try FileManager.default.createDirectory(atPath: draft.downloads, withIntermediateDirectories: true)
            try await api.configure(directory: draft.downloads, limit: draft.limit, ratio: ratio)
        }
        downloadPath = draft.downloads
        limit = draft.limit
        seedRatio = ratio
        movies = draft.movies
        shows = draft.shows
        autoCopy = draft.automatic
        let defaults = UserDefaults.standard
        defaults.set(movies, forKey: "movies")
        defaults.set(shows, forKey: "shows")
        defaults.set(autoCopy, forKey: "autoCopy")
        defaults.set(draft.reduceMotion, forKey: "reduceMotion")
        wake()
    }

    func destination(_ item: Item) -> String {
        switch item.kind { case .movie: movies; case .tv: shows; case .other: "" }
    }

    func organize(_ item: Item, move: Bool) {
        let folder = destination(item)
        guard item.transfer.job == nil, let library, let api = engine?.rpc, !folder.isEmpty, item.transfer.complete,
              organizing.insert(item.id).inserted else { return }
        let root = URL(fileURLWithPath: folder)
        Task {
            defer { organizing.remove(item.id) }
            do {
                if move {
                    let target = try Library.destination(for: item, root: root)
                    guard !FileManager.default.fileExists(atPath: target.path) else {
                        throw Failure("The destination already exists. Choose Copy to merge media safely.")
                    }
                    try await api.perform(.relocate(target.path), on: [item.id])
                    message = "Move requested for \(item.title)"
                } else {
                    let files = try await api.files(item.id)
                    let path = try await library.copy(item, files: files, to: root)
                    message = "Organized in \(path.lastPathComponent)"
                }
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await ClientModel.shared.launch() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await ClientModel.shared.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
