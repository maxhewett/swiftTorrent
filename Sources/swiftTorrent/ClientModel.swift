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
                    await self?.refresh()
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
                let rates = transfers.reduce(into: Bandwidth()) { total, transfer in
                    total.down += transfer.rateDownload
                    total.up += transfer.rateUpload
                }
                if rates != Bandwidth() || samples.contains(where: { $0 != Bandwidth() }) {
                    samples = Array(samples.suffix(29)) + [rates]
                }
            }
            let incoming = await library.items(transfers)
            if incoming != items {
                items = incoming
                if current == nil { selected = nil }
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
            let line = "Profile refresh: \(items.count) rows, visible=\(visible), online=\(online)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        let seconds = pending ? 0 : !online ? 10 : !visible ? 12 : items.contains { $0.transfer.active } ? 2 : 6
        pending = false
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.wake()
        }
    }

    // The in-flight RPC must outlive the timer that woke it.
    func wake() { Task { await refresh() } }

    func loadFiles() async {
        guard let id = selected, let api = engine?.rpc else { return }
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
        guard let library, let api = engine?.rpc, !folder.isEmpty, item.transfer.complete,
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
