import Foundation

enum SeasonMarker {
    private static let range = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[. _(\[])(?:s|seasons?[. _-]*)(\d{1,2})[. _]*(?:-|–|to|&|\+|,|\.(?=s))[. _]*(?:s(?:eason[. _-]*)?)?(\d{1,2})(?=$|[. _)\]\-])"#
    )
    private static let marker = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[. _(\[\-])(?:s(?:eason[. _-]*)?(\d{1,2})(?=e\d|[. _)\]\-]|$)|(\d{1,2})x\d{1,3}(?=[. _)\]\-]|$))"#
    )

    static func pack(_ text: String) -> [Int] {
        guard let hit = range.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let first = Int((text as NSString).substring(with: hit.range(at: 1))),
              let last = Int((text as NSString).substring(with: hit.range(at: 2))), first < last else { return [] }
        let join = (text as NSString).substring(with: hit.range).lowercased()
        return join.contains("-") || join.contains("–") || join.contains("to") ? Array(first...last) : [first, last]
    }

    static func number(_ text: String) -> Int? {
        if text.lowercased() == "specials" { return 0 }
        guard let match = marker.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), pack(text).isEmpty else { return nil }
        let group = match.range(at: 1).location == NSNotFound ? 2 : 1
        return Int((text as NSString).substring(with: match.range(at: group)))
    }
}

/// Build a plan from the engine's file manifest without traversing the download tree.
public struct MediaPlan: Sendable {
    public struct Entry: Sendable {
        public let input, output: URL
        let length: Int64
    }
    public let entries: [Entry]
    public let destination: URL
    let source, root: URL

    static let media: Set<String> = [
        "avi", "mkv", "m4v", "mp4", "mov", "mpg", "mpeg", "m2ts", "ts", "webm", "wmv",
        "flac", "mp3", "m4a", "wav", "ogg", "srt", "ass", "ssa", "sub", "sup", "vtt", "idx", "nfo"
    ]

    public init(item: Item, files: [PayloadFile], root: URL) throws {
        guard item.transfer.job == nil, item.transfer.complete, item.kind != .other,
              item.transfer.downloadDir.hasPrefix("/"), root.isFileURL else {
            throw Failure("Select a completed local movie or TV download.")
        }
        try self.init(source: URL(fileURLWithPath: item.transfer.downloadDir, isDirectory: true),
                      title: item.title, year: item.year, kind: item.kind, fallback: item.season,
                      multiple: item.packSeasons.count > 1, files: files, root: root)
    }

    init(source: URL, title: String, year: Int?, kind: LibraryKind, fallback: Int?, multiple: Bool,
                 files: [PayloadFile], root: URL) throws {
        self.root = root.standardizedFileURL
        self.source = source.standardizedFileURL
        let wanted = files.filter { $0.wanted && $0.done == $0.length && $0.length > 0 }
        let top = Set(wanted.map { $0.name.split(separator: "/").first.map(String.init) })
        let strip = top.count == 1 && wanted.allSatisfy { $0.name.contains("/") }
        var result = [Entry]()
        var outputs = Set<String>()
        var folders = Set<URL>()
        for file in wanted {
            var parts = file.name.components(separatedBy: "/")
            guard let leaf = parts.popLast(), !leaf.isEmpty, !file.name.contains("\0"),
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw Failure("Invalid file path in torrent.")
            }
            let ext = (leaf as NSString).pathExtension.lowercased()
            guard Self.media.contains(ext) else { continue }
            let input = source.appendingPathComponent(file.name)
            let parent = parts.reversed().compactMap(SeasonMarker.number).first
            if strip { parts.removeFirst() }
            let season: Int?
            if kind == .tv {
                season = SeasonMarker.number(leaf) ?? parent ?? fallback
                if season == nil && multiple && ext != "nfo" {
                    throw Failure("Cannot determine the season of \(leaf). No files were moved.")
                }
                // Remove existing season wrappers but keep useful subfolders such as Subs/en.
                parts.removeAll { SeasonMarker.number($0) != nil }
            } else { season = nil }
            let folder = try Library.destination(title: title, year: year, kind: kind, root: self.root, season: season)
            folders.insert(folder)
            let relative = (parts + [leaf]).joined(separator: "/")
            let output = folder.appendingPathComponent(relative)
            guard outputs.insert(output.path.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw Failure("Two files would share the name \(leaf). Nothing was overwritten.")
            }
            result.append(Entry(input: input, output: output, length: file.length))
        }
        guard let first = folders.first else { throw Failure("No completed media files selected.") }
        destination = folders.count == 1 ? first : try Library.destination(title: title, year: year, kind: kind, root: self.root, season: nil)
        entries = result
    }

    /// Manual review of one film or show folder. This never runs from the queue timer.
    public static func review(folder: URL, title: String, kind: LibraryKind, root: URL, year: Int? = nil, stableBefore: Date? = nil) async throws -> MediaPlan {
        let fm = FileManager.default
        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        let target = root.resolvingSymlinksInPath().standardizedFileURL
        guard kind != .other, base.isFileURL, target.isFileURL, base.path != "/",
              !(target.path + "/").hasPrefix(base.path + "/") else {
            throw Failure("Choose a single release folder outside the destination.")
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let scan = fm.enumerator(at: base, includingPropertiesForKeys: Array(keys),
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw Failure("Cannot read the selected folder.")
        }
        var files = [PayloadFile]()
        var visited = 0
        while let url = scan.nextObject() as? URL {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true { scan.skipDescendants(); continue }
            if let stableBefore {
                visited += 1
                guard visited <= 5000, scan.level <= 8 else { throw Failure("Choose a smaller release folder.") }
                guard (values.contentModificationDate ?? .distantFuture) < stableBefore,
                      !["part", "crdownload", "partial", "tmp", "download"].contains(url.pathExtension.lowercased())
                else { throw Failure("This folder may still be downloading. Check it again later.") }
            }
            guard values.isRegularFile == true, let size = values.fileSize,
                  media.contains(url.pathExtension.lowercased()) else { continue }
            // FileManager can enumerate /var via /private/var on macOS.
            let path = url.standardizedFileURL.path
            let absolute = path.hasPrefix(base.path + "/") ? path : url.resolvingSymlinksInPath().standardizedFileURL.path
            guard absolute.hasPrefix(base.path + "/") else { throw Failure("File outside the selected folder.") }
            let relative = String(absolute.dropFirst(base.path.count + 1))
            files.append(PayloadFile(id: files.count, name: relative, length: Int64(size), done: Int64(size),
                                     wanted: true, priority: 0))
        }
        if stableBefore != nil {
            files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return try MediaPlan(source: base, title: title, year: year, kind: kind,
                             fallback: SeasonMarker.number(base.lastPathComponent),
                             multiple: !SeasonMarker.pack(base.lastPathComponent).isEmpty, files: files, root: target)
    }

    public func overlaps(_ paths: [String]) -> Bool {
        paths.contains { path in
            let other = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path.lowercased() + "/"
            let folder = source.path.lowercased() + "/"
            return folder.hasPrefix(other) || other.hasPrefix(folder)
        }
    }
}

// A single off-main writer keeps disk and network traffic bounded. All paths
// are checked before the first copy. Existing files are never replaced.
actor MediaCopier {
    func copy(_ item: Item, files: [PayloadFile], to root: URL) throws -> URL {
        let plan = try MediaPlan(item: item, files: files, root: root)
        try apply(plan)
        return plan.destination
    }

    private func validate(_ plan: MediaPlan) throws -> [MediaPlan.Entry] {
        let fm = FileManager.default
        let source = plan.source.resolvingSymlinksInPath().path + "/"
        let target = plan.root.resolvingSymlinksInPath().path + "/"
        if target.hasPrefix("/Volumes/") {
            let mount = "/" + target.split(separator: "/").prefix(2).joined(separator: "/")
            guard fm.fileExists(atPath: mount) else { throw Failure("The destination volume is offline.") }
        }
        var pending = [MediaPlan.Entry]()
        for entry in plan.entries {
            try Task.checkCancellation()
            let input = entry.input, output = entry.output
            let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == Int(entry.length),
                  input.resolvingSymlinksInPath().path.hasPrefix(source),
                  output.resolvingSymlinksInPath().path.hasPrefix(target) else {
                throw Failure("File missing, changed or outside its folder. Check \(input.lastPathComponent).")
            }
            if fm.fileExists(atPath: output.path) {
                let existing = try output.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard existing.isRegularFile == true, existing.isSymbolicLink != true,
                      existing.fileSize == values.fileSize,
                      fm.contentsEqual(atPath: input.path, andPath: output.path) else {
                    throw Failure("A different copy of \(output.lastPathComponent) already exists.")
                }
            } else {
                pending.append(entry)
            }
        }
        return pending
    }

    func apply(_ plan: MediaPlan, trashOriginals: Bool = false) throws {
        let fm = FileManager.default
        let pending = try validate(plan)
        for entry in pending {
            try Task.checkCancellation()
            let parent = entry.output.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            guard parent.resolvingSymlinksInPath().path.hasPrefix(plan.root.resolvingSymlinksInPath().path + "/")
            else { throw Failure("Destination outside the selected library.") }
            let temp = parent.appendingPathComponent(".swiftTorrent-\(UUID().uuidString)")
            defer { if fm.fileExists(atPath: temp.path) { try? fm.removeItem(at: temp) } }
            try fm.copyItem(at: entry.input, to: temp)
            try fm.moveItem(at: temp, to: entry.output)
        }
        // This path is only reached by the explicitly confirmed folder tool.
        // Never trash a pre-existing duplicate or any file outside the plan.
        if trashOriginals {
            for entry in pending {
                try Task.checkCancellation()
                guard entry.input.resolvingSymlinksInPath().path == entry.input.path,
                      entry.output.resolvingSymlinksInPath().path == entry.output.path,
                      fm.contentsEqual(atPath: entry.input.path, andPath: entry.output.path) else {
                    throw Failure("Verification failed. The original was kept.")
                }
                try fm.trashItem(at: entry.input, resultingItemURL: nil)
            }
        }
    }
}
