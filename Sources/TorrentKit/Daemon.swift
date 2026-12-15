import Foundation

/// Private configuration and credentials keep the new engine independent of
/// both legacy swiftTorrent and any Transmission installation on this Mac.
@MainActor
public final class Daemon {
    public let root: URL
    public let port: Int
    public let password: String
    public let rpc: Transmission
    private let binary: URL
    private let offline: Bool
    private var child: Process?
    private var generation = 0
    public var exited: Bool { child?.isRunning == false }
    private var directory: URL { root.appendingPathComponent("Engine", isDirectory: true) }

    public init(root: URL, binary: URL, port: Int = 19091, offline: Bool = false) throws {
        self.root = root
        self.binary = binary
        self.port = port
        self.offline = offline
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let secret = root.appendingPathComponent("rpc.key")
        if FileManager.default.fileExists(atPath: secret.path) {
            password = try String(contentsOf: secret, encoding: .utf8)
        } else {
            password = UUID().uuidString
            try password.write(to: secret, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secret.path)
        }
        rpc = Transmission(port: port, password: password)
    }

    public func start() async throws -> SessionInfo {
        let attempt = generation
        if let current = try? await rpc.info() { return try validate(current) }
        guard attempt == generation else { throw CancellationError() }
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binary.path) else {
            throw Failure("Engine missing. Build the app using scripts/build.sh.")
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        var settings: [String: Any] = [:]
        if fm.fileExists(atPath: settingsURL.path) {
            guard let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any] else {
                throw Failure("Engine settings are unreadable.")
            }
            settings = saved
        } else {
            let base = offline ? root : fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            settings["download_dir"] = base.appendingPathComponent("swiftTorrent Next").path
            settings["peer_port"] = offline ? Int.random(in: 50000...60000) : 51423
            settings["download_queue_size"] = 5
            settings["cache_size_mib"] = 4
            settings["port_forwarding_enabled"] = false
        }
        settings["rpc_bind_address"] = "127.0.0.1"
        settings["rpc_port"] = port
        settings["rpc_authentication_required"] = true
        settings["rpc_username"] = "swiftTorrent"
        settings["rpc_password"] = password
        settings["rpc_whitelist_enabled"] = true
        settings["rpc_whitelist"] = "127.0.0.1"
        if offline {
            for key in ["dht_enabled", "pex_enabled", "lpd_enabled", "port_forwarding_enabled"] { settings[key] = false }
            settings["bind_address_ipv4"] = "127.0.0.1"
            settings["bind_address_ipv6"] = "::1"
        }
        try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]).write(to: settingsURL, options: .atomic)
        let job = Process()
        job.executableURL = binary
        job.arguments = ["--foreground", "--config-dir", directory.path, "--log-level", "error"]
        job.environment = ["HOME": fm.homeDirectoryForCurrentUser.path,
            "TRANSMISSION_WEB_HOME": binary.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/Web").path]
        job.standardOutput = FileHandle.nullDevice
        job.standardError = FileHandle.standardError
        try job.run()
        child = job
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(100))
            guard job.isRunning else { break }
            if let current = try? await rpc.info() { return try validate(current) }
        }
        if job.isRunning { job.terminate() }
        throw Failure("Could not start Transmission. Check port \(port) and the engine folder.")
    }

    private func validate(_ info: SessionInfo) throws -> SessionInfo {
        guard URL(fileURLWithPath: info.configDir).resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path
        else { throw Failure("The RPC port belongs to a different session.") }
        return info
    }

    public func stop() async {
        generation += 1
        if let job = child {
            if job.isRunning { job.terminate() }
            for _ in 0..<80 where job.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        } else if let current = try? await rpc.info(), (try? validate(current)) != nil {
            try? await rpc.close()
        }
        child = nil
    }
}
