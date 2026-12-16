import AppKit
import Observation
#if canImport(TorrentKit)
import TorrentKit
#endif
import UniformTypeIdentifiers

@MainActor @Observable
final class SABModel {
    private let keys = ServerKeys()
    private let isolated = CommandLine.arguments.contains("--isolated")
    private var client: SABClient?
    private var restored = false
    private var revision = 0
    private(set) var connectionID = UUID()
    private var activeIDs = Set<String>()
    private(set) var snapshot: SABQueue? {
        didSet { activeIDs = Set(snapshot?.slots.map(\.id) ?? []) }
    }
    private(set) var busy = false
    private(set) var refreshing = false
    private(set) var problem: String?
    var actionError: String?
    var base: URL? { client?.base }

    func restore() async {
        guard !restored else { return }
        restored = true
        if isolated {
            if let port = ProcessInfo.processInfo.environment["ST_TEST_SAB_PORT"].flatMap(UInt16.init) {
                client = try? SABClient(address: "http://127.0.0.1:\(port)/sabnzbd", key: "fixture")
                connectionID = UUID()
            }
            return
        }
        busy = true
        defer { busy = false }
        do {
            if let saved = try await keys.load("SABnzbd") {
                client = try SABClient(address: saved.address, key: saved.key)
                connectionID = UUID()
            }
        } catch { problem = error.localizedDescription }
    }

    func configure(address: String?, key: String = "") async throws {
        guard !busy, !isolated else { throw Failure("Connection changes are unavailable.") }
        busy = true
        defer { busy = false }
        let candidate = try address.map { try SABClient(address: $0, key: key) }
        let queue = try await candidate?.queue()
        try await keys.save(candidate.map { .init(address: $0.base.absoluteString, key: key) }, for: "SABnzbd")
        revision += 1
        client = candidate
        snapshot = queue
        problem = nil
        actionError = nil
        refreshing = false
        connectionID = UUID()
    }

    func observeQueue() async {
        let connection = connectionID
        await restore()
        // Restoring a saved server starts a new SwiftUI task for its connection ID.
        guard connection == connectionID else { return }
        var initial = true
        while !Task.isCancelled, client != nil {
            let visible = NSApp.occlusionState.contains(.visible)
            if initial || visible { await refresh() }
            initial = false
            let active = snapshot?.paused == false && snapshot?.slots.isEmpty == false
            let interval = !visible || problem != nil ? 20 : active ? 4 : 15
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        }
    }

    @ObservationIgnored private var lastRefresh = ContinuousClock.now - .seconds(60)
    var needsRefresh: Bool {
        guard restored else { return true }
        guard client != nil, !busy, !refreshing else { return false }
        let interval = problem != nil || snapshot?.paused == true || snapshot?.slots.isEmpty == true ? 15 : 5
        return lastRefresh.duration(to: .now) >= .seconds(interval)
    }

    func refresh() async {
        guard let client, !busy, !refreshing else { return }
        lastRefresh = .now
        let current = revision
        refreshing = true
        defer { if current == revision { refreshing = false } }
        do {
            let value = try await client.queue()
            guard !Task.isCancelled, current == revision else { return }
            if value != snapshot { snapshot = value }
            problem = nil
        } catch {
            if current == revision && !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    func canControl(_ job: SABJob) -> Bool {
        !busy && problem == nil && activeIDs.contains(job.id)
    }

    func run(_ action: SABClient.Action) {
        Task {
            do { try await perform(action) }
            catch { actionError = error.localizedDescription }
        }
    }

    func perform(_ action: SABClient.Action) async throws {
        guard let client, !busy else { throw Failure("SABnzbd is busy or disconnected.") }
        busy = true
        revision += 1
        refreshing = false
        let result: Result<Void, Error>
        do { try await client.perform(action); result = .success(()) }
        catch { result = .failure(error) }
        busy = false
        await refresh()
        try result.get()
    }

    func chooseFile() {
        guard client != nil, !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "nzb") ?? .data]
        if panel.runModal() == .OK, let url = panel.url { run(.upload(url)) }
    }
}
