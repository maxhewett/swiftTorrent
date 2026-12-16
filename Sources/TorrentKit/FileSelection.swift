import Foundation

/// Extensions are compared to the last path component, including in season packs.
public struct AllowedFileTypes: Equatable, Sendable {
    public static let media = "3gp, 3g2, aac, asf, ass, avi, divx, flac, flv, idx, m2ts, m4a, m4b, m4p, m4r, m4v, mka, mkv, mov, mp3, mp4, mpeg, mpg, nfo, oga, ogg, ogm, ogv, opus, smi, srt, ssa, sub, sup, ts, vob, vtt, wav, webm, wma, wmv"
    public let extensions: Set<String>

    public init?(_ input: String) {
        var types = Set<String>()
        for token in input.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let name = token.hasPrefix(".") ? token.dropFirst() : token
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
                return nil
            }
            types.insert(String(name))
        }
        guard !types.isEmpty else { return nil }
        extensions = types
    }

    public func allows(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }
}

/// Remember decisions, never the file list. A re-added torrent with the same
/// hash is a new download. Unknown magnets remain pending across restarts.
public struct FileRuleHistory: Codable, Sendable, Equatable {
    private var reviewed: [String: Int64] = [:]

    public init(existing: [Transfer]) {
        for transfer in existing where transfer.job == nil { mark(transfer) }
    }

    public func contains(_ transfer: Transfer) -> Bool {
        reviewed[transfer.id] == transfer.addedDate
    }

    public mutating func forget(_ id: String) {
        reviewed.removeValue(forKey: id)
    }

    public mutating func mark(_ transfer: Transfer) {
        reviewed[transfer.id] = transfer.addedDate
    }

    public mutating func pending(in queue: [Transfer]) -> [Transfer] {
        let ids = Set(queue.map(\.id))
        if reviewed.keys.contains(where: { !ids.contains($0) }) {
            reviewed = reviewed.filter { ids.contains($0.key) }
        }
        return queue.filter {
            $0.job == nil && !contains($0) && $0.metadataPercentComplete >= 1
        }
    }
}

extension Transmission {
    /// Skip only. Never change a peer client's existing skips to wanted.
    /// If nothing matches, keep data on disk and wait for a manual selection.
    public func apply(_ types: AllowedFileTypes, to hash: String, paused: Bool) async throws -> (skipped: Int, empty: Bool) {
        let payload = try await files(hash)
        guard !payload.isEmpty else { throw Failure("Waiting for torrent metadata.") }
        let wanted = payload.filter(\.wanted)
        let skip = wanted.filter { !types.allows($0.name) }.map(\.id)
        let empty = skip.count == wanted.count
        if empty && !paused { try await perform(.stop, on: [hash]) }
        if !skip.isEmpty { try await perform(.wanted(skip, false), on: [hash]) }
        return (skip.count, empty)
    }
}
