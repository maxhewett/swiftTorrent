import Foundation

/// Discovery only reads directory metadata. Enumerate a release on demand and
/// compare file contents only after an explicit cleanup request.
public struct FolderAudit: Sendable {
    public struct Roots: Equatable, Sendable {
        public let downloads, movies, shows: String
        public init(downloads: String, movies: String, shows: String) {
            self.downloads = downloads
            self.movies = movies
            self.shows = shows
        }
    }

    public struct Proposal: Identifiable, Equatable, Sendable {
        public enum Action: Sendable { case copy, rename }
        public let action: Action
        public let source, destination: URL
        public let kind: LibraryKind
        fileprivate let modified: Date
        fileprivate let root: URL
        fileprivate let folder: Bool
        public var id: String { source.path }
    }

    public struct Report: Sendable {
        public fileprivate(set) var proposals = [Proposal]()
        public fileprivate(set) var warnings = [String]()
        public fileprivate(set) var skipped = 0
    }

    public struct Review: Sendable {
        public let proposal: Proposal
        public let plan: MediaPlan?
        public let existing: Int
        public var duplicates: Bool { existing > 0 && existing == plan?.entries.count }
        fileprivate let stamps: [Stamp]
    }

    fileprivate struct Stamp: Equatable, Sendable {
        let path: String
        let size: Int?
        let modified: Date?
        let inode: UInt64?
        init(_ url: URL) throws {
            path = url.path
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  url.resolvingSymlinksInPath().path == path else { throw Failure("Check linked or missing files.") }
            modified = attributes[.modificationDate] as? Date
            size = attributes[.size] as? Int
            inode = attributes[.systemFileNumber] as? UInt64
        }
    }

    private var fm: FileManager { .default }
    private let media: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "ts", "webm", "wmv", "mpeg", "m2ts", "mpg"]
    private let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey,
                                            .contentModificationDateKey, .isPackageKey, .fileSizeKey]
    public init() {}

    private func canonical(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    private func overlaps(_ a: URL, _ b: URL) -> Bool {
        let x = a.path.lowercased() + "/", y = b.path.lowercased() + "/"
        return x.hasPrefix(y) || y.hasPrefix(x)
    }

    // Index once per snapshot. Each candidate costs at most one lookup per
    // ancestor even if thousands of torrents are seeding.
    private func protection(_ paths: [String]) -> (URL) -> Bool {
        var payloads = Set<String>(), ancestors = Set<String>()
        for path in Set(paths) {
            var key = canonical(path).path.lowercased()
            payloads.insert(key)
            while key.count > 1 {
                key = (key as NSString).deletingLastPathComponent
                if !ancestors.insert(key).inserted { break }
            }
        }
        return { url in
            var key = url.path.lowercased()
            if ancestors.contains(key) { return true }
            while !key.isEmpty {
                if payloads.contains(key) { return true }
                if key == "/" { break }
                key = (key as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    public func scan(_ roots: Roots, protected paths: [String], now: Date = Date()) async throws -> Report {
        var report = Report()
        let inUse = protection(paths)
        let cutoff = now.addingTimeInterval(-600)
        var destinations = [LibraryKind: URL]()
        var folders = [(LibraryKind, URL)]()
        for (kind, path) in [(LibraryKind.other, roots.downloads), (.movie, roots.movies), (.tv, roots.shows)] where !path.isEmpty {
            let url = canonical(path)
            guard path.hasPrefix("/"), url.path != "/", fm.isReadableFile(atPath: url.path) else {
                report.warnings.append("Cannot read \(path)")
                continue
            }
            guard !folders.contains(where: { overlaps($0.1, url) }) else {
                throw Failure("Choose separate, non-overlapping download, movie and TV folders.")
            }
            folders.append((kind, url))
            destinations[kind] = url
        }
        var remaining = 20000
        func visit(_ root: URL, categories: Bool = false, _ body: (URL, URLResourceValues, Date) throws -> Void) throws {
            guard remaining > 0 else { return }
            guard let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants],
                errorHandler: { _, _ in false }) else { report.warnings.append("Cannot read \(root.path)"); return }
            while let url = files.nextObject() as? URL {
                try Task.checkCancellation()
                guard remaining > 0 else { return }
                remaining -= 1
                guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true,
                      values.isPackage != true, let modified = values.contentModificationDate else { continue }
                // macOS may enumerate /private/var through /var or vice versa.
                // Rebuild from the canonical parent after rejecting symbolic links.
                let child = root.appendingPathComponent(url.lastPathComponent, isDirectory: values.isDirectory == true)
                if categories, values.isDirectory == true, LibraryKind.match(child.lastPathComponent) != nil {
                    try visit(child, body)
                    continue
                }
                guard modified < cutoff, !inUse(child) else { report.skipped += 1; continue }
                try body(child, values, modified)
            }
        }
        func rename(_ url: URL, to target: URL, kind: LibraryKind, modified: Date) {
            guard url.path != target.path else { return }
            if fm.fileExists(atPath: target.path) || inUse(target) {
                report.warnings.append("Already in use · \(target.lastPathComponent)")
                return
            }
            report.proposals.append(Proposal(action: .rename, source: url, destination: target,
                kind: kind, modified: modified, root: url.deletingLastPathComponent(), folder: true))
        }
        for (kind, root) in folders {
            try visit(root, categories: kind == .other) { url, info, date in
                let name = url.lastPathComponent
                let hint = ReleaseHint(name)
                if kind == .other {
                    guard let target = destinations[hint.kind], hint.kind != .other,
                          info.isDirectory == true || (info.isRegularFile == true && media.contains(url.pathExtension.lowercased())) else { return }
                    guard let folder = try? Library.destination(title: hint.title, year: hint.year,
                              kind: hint.kind, root: target, season: hint.season), !inUse(folder) else { return }
                    report.proposals.append(Proposal(action: .copy, source: url, destination: folder, kind: hint.kind,
                        modified: date, root: target, folder: info.isDirectory == true))
                } else if info.isDirectory == true {
                    if kind == .movie {
                        guard hint.kind == .movie, let folder = try? Library.destination(title: hint.title, year: hint.year,
                            kind: kind, root: root, season: nil) else { return }
                        rename(url, to: folder, kind: kind, modified: date)
                    } else {
                        // Keep distinguishing years in series names. Never turn a season into a show.
                        if name.contains(".") || name.contains("_") {
                            let clean = name.split(whereSeparator: { " ._".contains($0) }).joined(separator: " ")
                            if !clean.isEmpty {
                                rename(url, to: root.appendingPathComponent(clean), kind: kind, modified: date)
                                return
                            }
                        }
                        try visit(url) { season, values, changed in
                            guard values.isDirectory == true,
                                  season.lastPathComponent.range(of: #"(?i)^s(?:eason)?[ ._-]*\d{1,2}$"#, options: .regularExpression) != nil,
                                  let number = SeasonMarker.number(season.lastPathComponent) else { return }
                            rename(season, to: url.appendingPathComponent(String(format: "Season %02d", number)),
                                   kind: kind, modified: changed)
                        }
                    }
                }
            }
        }
        if remaining <= 0 { report.warnings.append("Stopped after 20,000 entries.") }
        report.proposals.sort { $0.source.lastPathComponent.localizedStandardCompare($1.source.lastPathComponent) == .orderedAscending }
        return report
    }

    private func check(_ row: Proposal, protected paths: [String]) throws {
        let source = URL(fileURLWithPath: row.source.path)
        let info = try source.resourceValues(forKeys: keys)
        let inUse = protection(paths)
        guard source.resolvingSymlinksInPath().path == row.source.path,
              row.destination.resolvingSymlinksInPath().path == row.destination.path,
              info.contentModificationDate == row.modified, info.isSymbolicLink != true,
              info.isDirectory == row.folder, fm.isReadableFile(atPath: row.root.path),
              !inUse(source), !inUse(row.destination) else {
            throw Failure("This location changed or is in use. Scan again.")
        }
        if row.action == .rename && fm.fileExists(atPath: row.destination.path) {
            throw Failure("A folder already exists at this destination.")
        }
    }

    public func preview(_ row: Proposal, protected paths: [String]) async throws -> Review {
        try check(row, protected: paths)
        guard row.action == .copy else { return Review(proposal: row, plan: nil, existing: 0, stamps: []) }
        let hint = ReleaseHint(row.source.lastPathComponent)
        let plan: MediaPlan
        if row.folder {
            plan = try await MediaPlan.review(folder: row.source, title: hint.title, kind: row.kind, root: row.root,
                                             year: hint.year, stableBefore: Date().addingTimeInterval(-600))
        } else {
            let size = Int64(try row.source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            let file = PayloadFile(id: 0, name: row.source.lastPathComponent, length: size, done: size, wanted: true, priority: 0)
            plan = try MediaPlan(source: row.source.deletingLastPathComponent(), title: hint.title, year: hint.year,
                                 kind: row.kind, fallback: hint.season, multiple: !hint.pack.isEmpty, files: [file], root: row.root)
        }
        guard plan.entries.contains(where: { media.contains($0.input.pathExtension.lowercased()) }) else {
            throw Failure("No video found. Use Review Folder for other media.")
        }
        var stamps = [Stamp]()
        var existing = 0
        let inUse = protection(paths)
        for entry in plan.entries {
            try Task.checkCancellation()
            guard !inUse(entry.output) else { throw Failure("A transfer uses the destination.") }
            stamps.append(try Stamp(entry.input))
            if fm.fileExists(atPath: entry.output.path) {
                existing += 1
                let copy = try Stamp(entry.output)
                guard copy.size == stamps.last?.size else { throw Failure("A different file named \(entry.output.lastPathComponent) exists.") }
                stamps.append(copy)
            }
        }
        return Review(proposal: row, plan: plan, existing: existing, stamps: stamps)
    }

    public func apply(_ review: Review, protected paths: [String], library: Library,
                      refreshProtection: @Sendable () async throws -> [String]) async throws {
        let row = review.proposal
        let fresh = try await preview(row, protected: paths)
        guard fresh.stamps == review.stamps, fresh.existing == review.existing else {
            throw Failure("Files changed since the preview. Scan again.")
        }
        guard let plan = fresh.plan else {
            try check(row, protected: try await refreshProtection())
            try fm.moveItem(at: row.source, to: row.destination)
            return
        }
        if !fresh.duplicates {
            try await library.organizeFolder(plan, trashOriginals: false)
            return
        }
        // Never trash a folder, a sidecar outside this plan or an unverified download.
        for entry in plan.entries {
            try Task.checkCancellation()
            guard fm.contentsEqual(atPath: entry.input.path, andPath: entry.output.path) else {
                throw Failure("Contents differ. All originals were kept.")
            }
        }
        let live = try await refreshProtection()
        try check(row, protected: live)
        let inUse = protection(live)
        for (index, entry) in plan.entries.enumerated() {
            try Task.checkCancellation()
            guard !inUse(entry.output),
                  try Stamp(entry.input) == fresh.stamps[index * 2],
                  try Stamp(entry.output) == fresh.stamps[index * 2 + 1] else {
                throw Failure("A file changed. Scan again before continuing.")
            }
            try fm.trashItem(at: entry.input, resultingItemURL: nil)
        }
    }
}
