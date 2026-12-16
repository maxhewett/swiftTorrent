import AppKit
import Observation
import TorrentKit
import UniformTypeIdentifiers

@MainActor @Observable
final class SABModel {
    private let keys = ServerKeys()
    private let isolated = CommandLine.arguments.contains("--isolated")
    private var client: SABClient?
    private var restored = false
    private var revision = 0
    private(set) var connectionID = UUID()
    private(set) var snapshot: SABQueue?
    private(set) var busy = false
    private(set) var refreshing = false
    private(set) var problem: String?
    var actionError: String?
    var base: URL? { client?.base }

    func restore() async {
        guard !restored, !isolated else { return }
        restored = true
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

    func refresh() async {
        guard let client, !busy, !refreshing else { return }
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

    func run(_ action: SABClient.Action) {
        guard let client, !busy else { return }
        // A read started before this command must never replace its result.
        busy = true
        revision += 1
        refreshing = false
        Task {
            do { try await client.perform(action) }
            catch { actionError = error.localizedDescription }
            busy = false
            await refresh()
        }
    }

    func chooseFile() {
        guard client != nil, !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "nzb") ?? .data]
        if panel.runModal() == .OK, let url = panel.url { run(.upload(url)) }
    }
}
