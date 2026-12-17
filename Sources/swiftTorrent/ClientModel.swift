import AppKit
import SwiftUI
import Observation
#if canImport(TorrentKit)
import TorrentKit
#endif

@MainActor @Observable
final class ClientModel {
    static let shared = ClientModel()
    private let isolated = CommandLine.arguments.contains("--isolated")
    let artwork = Artwork()
    let sab = SABModel()
    let web = WebDashboard()
    let dock = DockDisplay()
    @ObservationIgnored private var torrentReading = DockReading()
    @ObservationIgnored private var lastBrowserRead = ContinuousClock.now - .seconds(60)
    @ObservationIgnored private var backgroundSAB: Task<Void, Never>?

    func webActivity() {
        let first = lastBrowserRead.duration(to: .now) > .seconds(15)
        lastBrowserRead = .now
        if first && !NSApp.occlusionState.contains(.visible) { wake() }
        refreshBackgroundSAB()
    }

    // The queue window can be closed while the Dock and web UI are still in use.
    // Reuse the refresh timer and never block Transmission on the Usenet server.
    private func refreshBackgroundSAB() {
        guard backgroundSAB == nil, sab.needsRefresh else { return }
        backgroundSAB = Task { [weak self] in
            guard let self else { return }
            defer { self.backgroundSAB = nil }
            await sab.restore()
            guard sab.base != nil, sab.needsRefresh, !Task.isCancelled else { return }
            let previous = sab.snapshot
            await sab.refresh()
            if previous != sab.snapshot { await reloadSAB() }
            else { updateDock() }
        }
    }

    let audit = AuditModel()
    var showOrganiser = false
    var preferences = Preferences.Page.transfers
    var rpcPort: Int { isolated ? 29091 : legacyPort == 19091 ? 19092 : 19091 }
    private(set) var legacyPort: UInt16?
    private var oldServer: GrabServer?
    private var lastSeedCheck = ContinuousClock.now - .seconds(61)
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
    var commandsInFlight = 0
    private var attempted = Set<String>()
    private var organized = Set<String>()
    private var mediaWorker: Task<Void, Never>?
    var processingMedia: Bool { mediaWorker != nil }
    var mediaStatus: String?
    var cleanup = SeedCleanup(removeAtRatio: UserDefaults.standard.bool(forKey: "cleanupAtRatio"),
                              minutes: UserDefaults.standard.integer(forKey: "cleanupMinutes"))
    private var organizing = Set<String>()
    var error: String?
    var message: String?
    var selected: String? {
        didSet {
            guard oldValue != selected else { return }
            fileRequest += 1
            files = []
            fileError = nil
            showingFiles = false
        }
    }
    var files: [PayloadFile] = []
    var showingFiles = false
    var fileError: String?
    private(set) var editingFiles = Set<String>()
    @ObservationIgnored private var fileRequest = 0
    var allowedTypes = UserDefaults.standard.string(forKey: "allowedFileTypes") ?? AllowedFileTypes.media
    var filterFiles = UserDefaults.standard.object(forKey: "filterTorrentFiles") as? Bool
        ?? UserDefaults.standard.bool(forKey: "swiftTorrent.settings.autoFilterNonMediaFiles")
    @ObservationIgnored private var history = UserDefaults.standard.data(forKey: "fileRuleHistory").flatMap {
        try? JSONDecoder().decode(FileRuleHistory.self, from: $0)
    }
    @ObservationIgnored private var resumeAfterFiltering = Set<String>()
    private var inserting = 0
    private var insertionRevision = 0
    private var awaitingMetadata = false
    private var lastFileSample: Int64?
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

    // Join the two snapshots once so filters and organization see the same metadata.
    // Only local torrent transfers can report complete.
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
            web.snapshot = nil
            items = combined
            if current == nil { selected = nil }
            if autoCopy && online { scheduleImports() }
        }
    }

    private func updateDock() {
        guard !shuttingDown else { return }
        var reading = online ? torrentReading : DockReading()
        if let queue = sab.snapshot, sab.problem == nil { reading.includeUsenet(queue) }
        dock.update(reading)
    }

    func reloadSAB() async {
        updateDock()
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
                   .union(torrentItems.lazy.filter { $0.grab == nil }.map(\.id)))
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
            if NSApp.occlusionState.contains(.visible) || attempt == 0 || lastBrowserRead.duration(to: .now) < .seconds(15) {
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
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let upgrade = isolated ? nil : UpgradeSettings(support: support)
            if !isolated && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.maxhewett.swiftTorrent.next").isEmpty {
                throw Failure("Quit the earlier beta before opening swiftTorrent, then retry.")
            }
            legacyPort = upgrade?.port
            let root = upgrade?.root ?? scratch.appendingPathComponent("swiftTorrent-\(ProcessInfo.processInfo.processIdentifier)")
            #if DEBUG
            let fallback = URL(fileURLWithPath: ".build/engine/MacOS/transmission-daemon")
            let executable = FileManager.default.isExecutableFile(atPath: binary.path) ? binary : fallback
            #else
            let executable = binary
            #endif
            if isolated {
                filterFiles = false
                history = nil
                autoCopy = true
                movies = root.appendingPathComponent("Movies").path
                shows = root.appendingPathComponent("TV").path
                cleanup = SeedCleanup()
            }
            Task { await artwork.restore(scratch: isolated ? root : nil) }
            let daemon = try Daemon(root: root, binary: executable, port: rpcPort, offline: isolated)
            engine = daemon
            let storage = try Library(root: root)
            library = storage
            organized = await storage.organizedIDs
            if sab.snapshot != nil { await reloadSAB() }
            var info = try await daemon.start()
            if let upgrade {
                do {
                    try await upgrade.apply(to: self, api: daemon.rpc, info: info)
                    info = try await daemon.rpc.info()
                    if upgrade.legacy {
                        connection = "Restoring transfers…"
                        let api = daemon.rpc
                        let existing = Set(try await api.transfers().map(\.id))
                        let result = try await Upgrade.restore(from: upgrade.old, into: storage, paused: upgrade.paused,
                                                               cleaned: upgrade.cleaned, existing: existing) {
                            try await api.add(.magnet($0), category: $1, folder: $2, paused: $3)
                        }
                        organized = await storage.organizedIDs
                        if result.pending > 0 {
                            message = "\(result.pending) previous downloads couldn’t be restored. Check mounted folders and magnet support. Will retry on launch."
                        } else if result.imported > 0 {
                            message = "Restored \(result.imported) transfers. Transmission may recheck existing files."
                        }
                    }
                } catch { self.error = "Couldn’t finish importing earlier settings or transfers. \(error.localizedDescription)" }
            }
            guard !shuttingDown else { await daemon.stop(); return }
            downloadPath = info.downloadDir
            limit = info.downloadQueueSize
            seedRatio = info.seedRatioLimited ? info.seedRatioLimit : 0
            if filterFiles, history == nil {
                history = FileRuleHistory(existing: try await daemon.rpc.transfers())
                saveHistory()
            }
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
            web.start(directory: root, isolated: isolated, legacyPort: legacyPort) { [weak self] path, data in
                guard let self, await !self.shuttingDown else { throw Failure("swiftTorrent is closing.") }
                return try await self.webRequest(path, data)
            }
            for file in deferredFiles { open(file) }
            deferredFiles.removeAll()
            do {
                let receive: GrabServer.Handler = { [weak self] grab in
                    try await storage.record(grab)
                    if grab.hash.hasPrefix("sabnzbd_nzo_") { await self?.reloadSAB() }
                    else { await self?.refresh() }
                }
                if let upgrade, let legacyPort {
                    let legacy = LegacyRPC(username: upgrade.username, password: upgrade.password,
                                           enginePort: rpcPort, enginePassword: daemon.password)
                    oldServer = try GrabServer(port: legacyPort, legacy: legacy, onError: { [weak self] detail in
                        Task { @MainActor in self?.message = "Previous client port \(legacyPort) unavailable. " + detail }
                    }, receive: receive)
                }
                if grabPort != legacyPort {
                    server = try GrabServer(port: grabPort, onError: { [weak self] detail in
                        Task { @MainActor in self?.error = "Grab callback unavailable. " + detail }
                    }, receive: receive)
                }
            } catch { self.error = "Grab callback unavailable. " + error.localizedDescription }
            await refresh()
            if !isolated { audit.schedule(self) }
        } catch {
            connection = "Engine unavailable"
            self.error = error.localizedDescription
            engine = nil
        }
    }

    func shutdown() async {
        shuttingDown = true
        timer?.cancel()
        audit.stop()
        server?.stop()
        oldServer?.stop()
        web.stop()
        backgroundSAB?.cancel()
        mediaWorker?.cancel()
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
            let checkTime = cleanup.minutes > 0 && lastSeedCheck.duration(to: .now) >= .seconds(60)
            let revision = insertionRevision
            var transfers = try await engine.rpc.transfers(includeSeedTime: checkTime)
            if revision == insertionRevision, await filterNewTorrents(transfers, api: engine.rpc) {
                transfers = try await engine.rpc.transfers(includeSeedTime: checkTime)
            }
            torrentReading = transfers.reduce(into: DockReading()) { $0.includeTorrent($1) }
            if checkTime { lastSeedCheck = .now }
            // Reuse the queue snapshot. Rapid actions do not advance the graph.
            if lastSample.duration(to: .now) >= .seconds(1) {
                lastSample = .now
                let sabRate = sab.problem == nil ? sab.snapshot?.bytesPerSecond ?? 0 : 0
                let rates = Bandwidth(down: torrentReading.download + sabRate, up: torrentReading.upload)
                if rates != Bandwidth() || samples.contains(where: { $0 != Bandwidth() }) {
                    samples = Array(samples.suffix(29)) + [rates]
                }
            }
            let incoming = await library.items(transfers)
            if incoming != torrentItems {
                torrentItems = incoming
                publish()
            }
            if !online { online = true; message = nil; if autoCopy { scheduleImports() } }
            if showingFiles && NSApp.occlusionState.contains(.visible), let t = current?.transfer,
               files.isEmpty || lastFileSample != t.leftUntilDone || t.status == 2 {
                await loadFiles()
            }
            if cleanup.removeAtRatio || checkTime {
                let ids = items.filter { item in
                    cleanup.eligible(item.transfer, ratio: seedRatio) && !organizing.contains(item.id)
                        && (!autoCopy || organized.contains(item.id) || destination(item).isEmpty)
                }.map(\.id)
                if !ids.isEmpty {
                    try await engine.rpc.perform(.remove, on: ids)
                    message = "Cleared \(ids.count) seeded transfers. Downloads kept."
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
        updateDock()
        let visible = NSApp.occlusionState.contains(.visible)
        if isolated {
            let matched = items.count { $0.transfer.job != nil && $0.grab != nil }
            let line = "Profile refresh: \(items.count) rows, visible=\(visible), online=\(online), SAB matches=\(matched)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        if !visible && (dock.settings.overlay || dock.settings.badge) && sab.base != nil {
            refreshBackgroundSAB()
        }
        let browser = lastBrowserRead.duration(to: .now) < .seconds(15)
        let seconds: Int
        if pending { seconds = 0 }
        else if !online { seconds = 10 }
        else if awaitingMetadata { seconds = 2 }
        else if !visible && !browser { seconds = 12 }
        else { seconds = torrentItems.contains { $0.transfer.active } ? 2 : 6 }
        pending = false
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.wake()
        }
    }

    // The in-flight RPC must outlive the timer that woke it.
    func wake() { Task { await refresh() } }

    func loadFiles() async {
        guard let item = current, item.transfer.job == nil, let id = selected, let api = engine?.rpc,
              item.transfer.metadataPercentComplete >= 1, !editingFiles.contains(id) else { return }
        fileRequest += 1
        let request = fileRequest
        do {
            let next = try await api.files(id)
            guard request == fileRequest, id == selected else { return }
            fileError = nil
            lastFileSample = item.transfer.leftUntilDone
            if next != files { files = next }
        } catch {
            if request == fileRequest && id == selected { fileError = error.localizedDescription }
        }
    }

    func changeFiles(_ action: Command, item: Item) {
        let id = item.id
        guard item.transfer.job == nil, id == selected, let api = engine?.rpc,
              online, !shuttingDown, editingFiles.insert(id).inserted else { return }
        fileRequest += 1
        let skipAll: Bool
        if case .wanted(let indices, false) = action {
            let skip = Set(indices)
            skipAll = files.allSatisfy { !$0.wanted || skip.contains($0.id) }
        } else { skipAll = false }
        commandsInFlight += 1
        Task {
            defer { commandsInFlight -= 1 }
            do {
                if skipAll && !item.transfer.individuallyPaused { try await api.perform(.stop, on: [id]) }
                try await api.perform(action, on: [id])
            } catch { self.error = error.localizedDescription }
            editingFiles.remove(id)
            lastFileSample = nil
            await refresh()
            if showingFiles && selected == id && lastFileSample == nil { await loadFiles() }
        }
    }

    private func saveHistory() {
        guard !isolated else { return }
        let data = history.flatMap { try? JSONEncoder().encode($0) }
        UserDefaults.standard.set(data, forKey: "fileRuleHistory")
    }

    // Direct file adds start paused. Duplicates keep their current state.
    // Magnets need to run to fetch metadata. RPC adds arrive via the same
    // queue snapshot, so no second directory scan or polling task is needed.
    @discardableResult
    func enqueue(_ source: Transmission.Source, api: Transmission, category: String?, paused: Bool, match: MediaMatch? = nil) async throws -> String {
        let hold: Bool
        if case .torrent = source { hold = filterFiles } else { hold = false }
        inserting += 1
        defer { inserting -= 1; insertionRevision += 1 }
        let result = try await api.insert(source, category: category, paused: paused || hold)
        if result.inserted && filterFiles {
            history?.forget(result.id)
            if hold && !paused { resumeAfterFiltering.insert(result.id) }
        }
        if let match {
            if result.inserted { try await library?.record(match.grab(key: result.id)) }
            else { message = "Already in the queue. Use Match in the inspector to change its title." }
        }
        return result.id
    }

    private func filterNewTorrents(_ transfers: [Transfer], api: Transmission) async -> Bool {
        guard inserting == 0 else { return false }
        awaitingMetadata = false
        var changed = false
        // Only prune holds against a snapshot taken after their insert.
        if !resumeAfterFiltering.isEmpty { resumeAfterFiltering.formIntersection(transfers.map(\.id)) }
        let previous = history
        if filterFiles, history != nil {
            let candidates = history?.pending(in: transfers) ?? []
            awaitingMetadata = transfers.contains {
                $0.metadataPercentComplete < 1 && $0.status == 4 && history?.contains($0) != true
            }
            for row in candidates {
                guard !shuttingDown, filterFiles, let rule = AllowedFileTypes(allowedTypes) else { break }
                do {
                    let result = try await api.apply(rule, to: row.id, paused: row.status == 0)
                    history?.mark(row)
                    changed = changed || result.skipped > 0 || result.empty
                    if result.empty {
                        resumeAfterFiltering.remove(row.id)
                        message = "No allowed files in \(row.name). Choose files in the inspector, then resume."
                    }
                } catch {
                    message = "Couldn’t filter \(row.name). Will retry. \(error.localizedDescription)"
                }
            }
            if history != previous { saveHistory() }
        }
        // A failed file lookup must never accidentally start an unfiltered add.
        if !resumeAfterFiltering.isEmpty {
            for row in transfers where resumeAfterFiltering.contains(row.id) {
                guard !shuttingDown, !filterFiles || history?.contains(row) == true else { continue }
                resumeAfterFiltering.remove(row.id)
                do {
                    try await api.perform(.start, on: [row.id])
                    changed = true
                } catch { message = "Couldn’t start \(row.name). Resume it manually." }
            }
        }
        return changed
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
        if case .start = action, item.transfer.needsFileChoice {
            selected = item.id
            showingFiles = true
            return
        }
        if let job = item.transfer.job {
            guard sab.canControl(job) else { return }
            switch action {
            case .start: sab.run(.resume(job))
            case .stop: sab.run(.pause(job))
            case .remove: sab.run(.remove(job))
            default: break
            }
            return
        }
        run { try await $0.perform(action, on: [item.id]) }
    }

    func add(_ source: Transmission.Source, category: String? = nil, paused: Bool = false, chooseFiles: Bool = false, match: MediaMatch? = nil) {
        run { api in
            let key = try await self.enqueue(source, api: api, category: match?.kind.rawValue ?? category, paused: paused, match: match)
            self.showOrganiser = false
            self.selected = key
            self.showingFiles = chooseFiles
            self.addInput = ""
            self.showingAdd = false
        }
    }

    func rematch(_ item: Item, to match: MediaMatch) {
        guard let library else { error = "Wait for the library to open."; return }
        let grab = match.grab(key: item.id)
        if item.transfer.job != nil {
            Task {
                do {
                    try await library.record(grab)
                    await reloadSAB()
                } catch { self.error = error.localizedDescription }
            }
            return
        }
        run { api in
            try await api.perform(.category(match.kind.rawValue, existing: item.transfer.labels), on: [item.id])
            try await library.record(grab)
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
        if draft.filterFiles != filterFiles {
            if draft.filterFiles { history = FileRuleHistory(existing: try await api.transfers()) }
            else { history = nil }
            saveHistory()
        }
        filterFiles = draft.filterFiles
        allowedTypes = draft.allowedTypes
        downloadPath = draft.downloads
        limit = draft.limit
        seedRatio = ratio
        movies = draft.movies
        shows = draft.shows
        autoCopy = draft.automatic
        cleanup = draft.cleanup
        if !draft.limitSeeding { cleanup.removeAtRatio = false }
        attempted.removeAll()
        let defaults = UserDefaults.standard
        defaults.set(filterFiles, forKey: "filterTorrentFiles")
        defaults.set(allowedTypes, forKey: "allowedFileTypes")
        defaults.set(movies, forKey: "movies")
        defaults.set(shows, forKey: "shows")
        defaults.set(autoCopy, forKey: "autoCopy")
        defaults.set(cleanup.removeAtRatio, forKey: "cleanupAtRatio")
        defaults.set(cleanup.minutes, forKey: "cleanupMinutes")
        defaults.set(draft.reduceMotion, forKey: "reduceMotion")
        dock.settings = draft.dock
        draft.dock.save(defaults)
        updateDock()
        if autoCopy { scheduleImports() }
        wake()
    }

    func destination(_ item: Item) -> String {
        switch item.kind { case .movie: movies; case .tv: shows; case .other: "" }
    }

    func protects(_ plan: MediaPlan) -> Bool {
        !online || plan.overlaps([downloadPath] + torrentItems.map { $0.transfer.downloadDir })
    }

    func organizeFolder(_ plan: MediaPlan, trash: Bool) async throws {
        guard let library, let api = engine?.rpc else { throw Failure("Waiting for the transfer engine.") }
        if trash {
            let rows = try await api.transfers()
            let paths = [downloadPath] + rows.map(\.downloadDir)
            let resolved = await Task.detached(priority: .utility) {
                paths.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().path }
            }.value
            guard !plan.overlaps(resolved) else { throw Failure("A torrent uses this location.") }
        }
        try await library.organizeFolder(plan, trashOriginals: trash)
        mediaStatus = "Organized files in \(plan.destination.path)"
    }

    var auditRoots: FolderAudit.Roots { .init(downloads: downloadPath, movies: movies, shows: shows) }

    func protectedLocations(_ transfers: [Transfer]) -> [String] {
        var paths = [String]()
        for row in transfers {
            let dir = row.job == nil ? row.downloadDir : downloadPath
            guard !dir.isEmpty else { continue }
            let base = URL(fileURLWithPath: dir, isDirectory: true)
            paths.append(base.appendingPathComponent(row.name, isDirectory: false).path)
            let downloads = URL(fileURLWithPath: downloadPath, isDirectory: true).standardizedFileURL
            if base.standardizedFileURL.path != downloads.path &&
                !(base.standardizedFileURL.deletingLastPathComponent().path == downloads.path &&
                  LibraryKind.match(base.lastPathComponent) != nil) {
                paths.append(base.path)
            }
        }
        return paths
    }

    private func liveProtection(_ roots: FolderAudit.Roots) async throws -> [String] {
        guard let api = engine?.rpc, !shuttingDown, online else { throw Failure("Wait for the transfer engine.") }
        let rows = try await api.transfers()
        if sab.base != nil { await sab.refresh() }
        guard sab.problem == nil, !sab.busy, !sab.refreshing, auditRoots == roots, !processingMedia, organizing.isEmpty,
              !shuttingDown else { throw Failure("Check your folders and connections and wait for existing operations to finish.") }
        return protectedLocations(rows + (sab.snapshot?.transfers ?? []))
    }

    func approve(_ review: FolderAudit.Review, roots: FolderAudit.Roots) async throws {
        guard let library else { throw Failure("Wait for the library.") }
        commandsInFlight += 1
        defer { commandsInFlight -= 1 }
        let paths = try await liveProtection(roots)
        try await FolderAudit().apply(review, protected: paths, library: library) {
            try await self.liveProtection(roots)
        }
    }

    func organizeCompleted() {
        attempted.removeAll()
        scheduleImports(manual: true)
    }

    private func scheduleImports(manual: Bool = false) {
        guard mediaWorker == nil, let library, let api = engine?.rpc else { return }
        let ids = items.filter {
            $0.transfer.complete && $0.transfer.error == 0 && [0, 5, 6].contains($0.transfer.status)
                && !destination($0).isEmpty && !organized.contains($0.id)
                && !attempted.contains($0.id) && !organizing.contains($0.id)
        }.map(\.id)
        guard !ids.isEmpty else {
            if manual { mediaStatus = "No new completed movies or shows to organize." }
            return
        }
        mediaWorker = Task(priority: .utility) {
            defer {
                mediaWorker = nil
                if autoCopy && !shuttingDown { scheduleImports() }
            }
            var completed = 0, failures = 0
            for id in ids {
                guard !Task.isCancelled, manual || autoCopy else { break }
                guard let item = items.first(where: { $0.id == id }), item.transfer.complete,
                      !destination(item).isEmpty, !organized.contains(id), organizing.insert(id).inserted else { continue }
                defer { organizing.remove(id) }
                attempted.insert(id)
                mediaStatus = "Organizing \(completed + failures + 1) of \(ids.count) · \(item.title)"
                let folder = URL(fileURLWithPath: destination(item))
                do {
                    let files = try await api.files(id)
                    _ = try await library.copy(item, files: files, to: folder)
                    organized.insert(id)
                    completed += 1
                } catch {
                    failures += 1
                    message = "\(item.title) · \(error.localizedDescription) Retry from Settings → Folders."
                }
            }
            mediaStatus = "Organized \(completed) transfers" + (failures > 0 ? " · \(failures) need attention" : "")
        }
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
                    organized.insert(item.id)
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
