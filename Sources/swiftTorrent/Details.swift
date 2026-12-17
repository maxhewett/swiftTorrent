import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif
import UniformTypeIdentifiers

struct Inspector: View {
    @Bindable var model: ClientModel
    let item: Item
    let close: () -> Void
    let remove: () -> Void
    @Environment(\.openSettings) private var openSettings
    @State private var move = false
    @State private var matching = false
    @State private var preview = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SourceMark(item.transfer)
                if item.transfer.job != nil { Text("· SABnzbd").font(.caption) }
                Spacer()
                Button(item.grab == nil ? "Match Title…" : "Edit Match…") { matching = true }
                    .buttonStyle(.link)
                    .sheet(isPresented: $matching) {
                        MatchEditor(model: model, name: item.transfer.name,
                                    initial: item.kind == .other ? nil : MediaMatch(item)) {
                            model.rematch(item, to: $0)
                        }
                    }
                Button("Close", systemImage: "xmark.circle.fill", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 22, height: 26).foregroundStyle(Color.supporting).help("Hide transfer details")
            }.padding(.horizontal, 18).frame(height: 34)
            Divider()
            HStack(spacing: 13) {
                Button { preview.toggle() } label: {
                    Poster(item: item, width: 72, artwork: model.artwork)
                        .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                }
                .buttonStyle(.plain).help("Preview artwork").accessibilityLabel("Preview artwork")
                .popover(isPresented: $preview, arrowEdge: .leading) {
                    VStack(alignment: .leading, spacing: 8) {
                        Poster(item: item, width: 224, artwork: model.artwork)
                        Text(item.title).font(.headline).lineLimit(2)
                        if !item.detail.isEmpty { Text(item.detail).foregroundStyle(Color.supporting).lineLimit(2) }
                    }.frame(width: 224).padding(12)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.system(size: 17, weight: .bold)).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true).help(item.title).textSelection(.enabled)
                    if !item.episodes.isEmpty, item.episodeTitle != item.transfer.name {
                        Text(item.episodeTitle).font(.callout.weight(.medium)).lineLimit(1)
                    }
                    Text(item.detail.isEmpty ? item.kind.title : item.detail)
                        .font(.callout).foregroundStyle(Color.supporting).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(18)
            if let job = item.transfer.job {
                ScrollView { usenet(job) }.frame(maxHeight: .infinity)
            } else {
                ChoiceStrip(selection: $model.showingFiles, options: [
                    .init(false, "Overview", "info.circle"),
                    .init(true, "Files", "folder")
                ])
                .padding(.horizontal, 18).padding(.bottom, 14)
                .task(id: model.showingFiles) { if model.showingFiles { await model.loadFiles() } }
                if model.showingFiles {
                    TorrentFiles(model: model, item: item)
                } else {
                    ScrollView { overview }.frame(maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Button(item.transfer.needsFileChoice && !model.showingFiles ? "Choose Files" : item.transfer.individuallyPaused ? "Resume" : "Pause",
                       systemImage: item.transfer.needsFileChoice && !model.showingFiles ? "folder" : item.transfer.individuallyPaused ? "play.fill" : "pause.fill") {
                    model.command(item.transfer.individuallyPaused ? .start : .stop, item: item)
                }
                .disabled(item.transfer.needsFileChoice && model.showingFiles)
                Spacer()
                Button("Remove…", systemImage: "trash", action: remove)
                    .buttonStyle(.plain).foregroundStyle(Color.supporting)
            }.padding(.horizontal, 18).frame(height: 52).disabled(!model.canControl(item))
        }
        .background(Color.panel.opacity(0.64))
        .confirmationDialog("Move the entire download to the library? This changes its path in Transmission and may affect *arr imports.", isPresented: $move) {
            Button("Move Torrent") { model.organize(item, move: true) }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Color.supporting)
            Spacer(minLength: 4)
            Text(value).fontWeight(.medium)
        }
    }

    private func usenet(_ job: SABJob) -> some View {
        let t = item.transfer
        return VStack(alignment: .leading, spacing: 13) {
            TransferProgress(transfer: t)
            if let left = job.remainingBytes, let total = job.totalBytes {
                stat("Downloaded", "\(bytes(max(0, total - left))) of \(bytes(total))")
            } else if let size = job.size { stat("Size", size) }
            if t.remaining != "—" { stat("Time left", t.remaining) }
            if t.rateDownload > 0 { stat("Download", rate(t.rateDownload)) }
            Divider()
            stat("Category", job.cat ?? "Default")
            stat("Priority", job.priority ?? "Normal")
            stat("Queue position", String(t.queuePosition + 1))
            Menu("Job actions") { SABJobActions(sab: model.sab, job: job) }
                .disabled(!model.canControl(item))
            if let problem = model.sab.problem { Text(problem).foregroundStyle(.orange) }
            if let base = model.sab.base { Link("Open SABnzbd", destination: base) }
            Divider()
            DisclosureGroup("Source details") {
                VStack(alignment: .leading, spacing: 9) {
                    Text(job.filename).textSelection(.enabled)
                    Text(job.id).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(Color.supporting)
                }.padding(.top, 8)
            }
        }.font(.callout.monospacedDigit()).padding(.horizontal, 18).padding(.bottom, 18)
    }

    private var overview: some View {
        let t = item.transfer
        return VStack(alignment: .leading, spacing: 13) {
            TransferProgress(transfer: t)
            if t.error != 0 { Text(t.errorString).foregroundStyle(.orange).textSelection(.enabled) }
            if let left = t.leftUntilDone, t.sizeWhenDone > 0 {
                stat("Downloaded", "\(bytes(max(0, t.sizeWhenDone - left))) of \(bytes(t.sizeWhenDone))")
            } else {
                stat("Size", bytes(t.sizeWhenDone))
            }
            if t.status == 4 { stat("Time left", t.remaining) }
            if t.rateDownload > 0 || t.rateUpload > 0 {
                HStack {
                    if t.rateDownload > 0 {
                        Label(rate(t.rateDownload), systemImage: "arrow.down").foregroundStyle(Color.oceanInk)
                            .accessibilityLabel("Download speed " + rate(t.rateDownload))
                    }
                    Spacer()
                    if t.rateUpload > 0 {
                        Label(rate(t.rateUpload), systemImage: "arrow.up").foregroundStyle(Color.sea)
                            .accessibilityLabel("Upload speed " + rate(t.rateUpload))
                    }
                }.fontWeight(.medium)
            }
            Divider()
            HStack {
                Text("Category").foregroundStyle(Color.supporting)
                Spacer()
                Picker("Category", selection: Binding(get: { item.kind }, set: { next in
                    model.command(.category(next.rawValue, existing: t.labels), item: item)
                })) {
                    ForEach(LibraryKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().controlSize(.small)
            }
            Divider()
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: t.downloadDir))
            } label: {
                Label("Open Download Folder", systemImage: "folder").foregroundStyle(Color.oceanInk)
            }.buttonStyle(.plain).help(t.downloadDir)
            if t.complete && item.kind != .other {
                if model.destination(item).isEmpty {
                    Button("Choose Media Folders…") {
                        model.preferences = .folders
                        openSettings()
                    }
                } else {
                    HStack {
                        Button("Copy Media") { model.organize(item, move: false) }
                        Button("Move Torrent…") { move = true }
                    }.controlSize(.small).disabled(!t.complete || model.isOrganizing)
                }
            }
            DisclosureGroup("Transfer details") {
                VStack(alignment: .leading, spacing: 9) {
                    stat("Connected peers", String(t.peersConnected))
                    stat("Upload ratio", t.uploadRatio < 0 ? "—" : String(format: "%.2f", t.uploadRatio))
                    Text(t.downloadDir).foregroundStyle(Color.supporting).textSelection(.enabled)
                    Text(t.name).textSelection(.enabled)
                    if let grab = item.grab {
                        ForEach(grab.ids.keys.sorted(), id: \.self) { key in
                            LabeledContent(key.uppercased(), value: grab.ids[key] ?? "").textSelection(.enabled)
                        }
                    }
                    Text(item.id).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(Color.supporting)
                }.padding(.top, 8)
            }
        }
        .font(.callout.monospacedDigit()).padding(.horizontal, 18).padding(.bottom, 18)
    }

}

private struct TorrentFiles: View {
    @State private var search = ""
    let model: ClientModel
    let item: Item

    private func change(_ files: [PayloadFile], wanted: Bool) {
        let ids = files.filter { $0.wanted != wanted }.map(\.id)
        if !ids.isEmpty { model.changeFiles(.wanted(ids, wanted), item: item) }
    }

    var body: some View {
        let files = model.files
        let selected = files.filter(\.wanted)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? files : files.filter { $0.name.localizedCaseInsensitiveContains(query) }
        let busy = model.editingFiles.contains(item.id)
        VStack(alignment: .leading, spacing: 0) {
            if let error = model.fileError {
                Text(error).foregroundStyle(Color.supporting)
                Button("Retry") { Task { await model.loadFiles() } }.padding(.top, 10)
            } else if files.isEmpty {
                let magnet = item.transfer.metadataPercentComplete < 1
                Label(magnet ? "Waiting for metadata" : "Loading files…", systemImage: "doc.badge.clock")
                    .fontWeight(.semibold)
                if magnet {
                    Text(item.transfer.individuallyPaused ? "Resume this magnet to fetch the list of files." : "You can choose files once the magnet has metadata.")
                        .foregroundStyle(Color.supporting).padding(.top, 6)
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(selected.count) of \(files.count) selected").fontWeight(.semibold)
                        Text("Total · \(bytes(selected.reduce(0) { $0 + $1.length }))")
                            .foregroundStyle(Color.supporting).font(.callout)
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Menu("File Options") {
                        Menu(query.isEmpty ? "Priority for Selected Files" : "Priority for Selected Matches") {
                            ForEach(FilePriority.allCases, id: \.self) { level in
                                Button(level.label) {
                                    let ids = matches.filter { $0.wanted && $0.priority != level.rawValue }.map(\.id)
                                    if !ids.isEmpty { model.changeFiles(.priority(ids, level), item: item) }
                                }
                            }
                        }.disabled(!matches.contains(where: \.wanted))
                        Divider()
                        if !query.isEmpty {
                            Button("Download Matches (\(matches.count))") { change(matches, wanted: true) }.disabled(matches.isEmpty)
                            Button("Skip Matches (\(matches.count))") { change(matches, wanted: false) }.disabled(matches.isEmpty)
                            Divider()
                        }
                        Button("Download All") { change(files, wanted: true) }.disabled(selected.count == files.count)
                        Button("Skip All and Pause") { change(files, wanted: false) }.disabled(selected.isEmpty)
                        if let allowed = AllowedFileTypes(model.allowedTypes), model.filterFiles {
                            Button("Skip Disallowed Types") {
                                change(files.filter { !allowed.allows($0.name) }, wanted: false)
                            }
                        }
                        Divider()
                        let groups = Dictionary(grouping: files) { ($0.name as NSString).pathExtension.lowercased() }
                        ForEach(groups.keys.sorted(), id: \.self) { ext in
                            let group = groups[ext] ?? []
                            Menu("\(ext.isEmpty ? "No extension" : ext.uppercased()) (\(group.count))") {
                                Button("Download") { change(group, wanted: true) }
                                Button("Skip") { change(group, wanted: false) }
                            }
                        }
                    }.fixedSize().accessibilityLabel("File options").help("Change priority or select files by type, search or all at once")
                }
                Text(selected.isEmpty ? "Select files, then resume the torrent." : "Uncheck to skip. High priority files download first.")
                    .font(.callout).foregroundStyle(Color.supporting)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 11)
                if files.count >= 6 {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color.supporting)
                        TextField("Find files or folders", text: $search)
                            .textFieldStyle(.plain).onExitCommand { search = "" }
                        if !search.isEmpty {
                            Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                                .buttonStyle(.plain).labelStyle(.iconOnly)
                        }
                    }
                    .padding(.horizontal, 9).frame(height: 29)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.bottom, 10)
                }
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if matches.isEmpty {
                            Text("No matching files").foregroundStyle(Color.supporting).padding(.top, 20)
                        }
                        ForEach(matches) { file in
                            fileRow(file)
                            Divider().opacity(0.65)
                        }
                    }
                }.id(item.id)
            }
            Spacer(minLength: 0)
        }
        .monospacedDigit().padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(!model.online || busy)
    }

    private func fileRow(_ file: PayloadFile) -> some View {
        let name = file.name as NSString
        let folder = name.deletingLastPathComponent
        return HStack(alignment: .top, spacing: 8) {
            Toggle(isOn: Binding(get: { file.wanted }, set: { change([file], wanted: $0) })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name.lastPathComponent).font(.callout.weight(.medium)).lineLimit(1)
                        .truncationMode(.middle)
                    if !folder.isEmpty && folder != item.transfer.name {
                        Text(folder).font(.caption).lineLimit(1).truncationMode(.middle)
                    }
                    Text(file.wanted ? "\(bytes(file.done)) of \(bytes(file.length))" : "Skipped · \(bytes(file.length))")
                        .font(.caption).foregroundStyle(Color.supporting)
                    if file.wanted && file.length > 0 {
                        Meter(fraction: Double(file.done) / Double(file.length), color: file.done == file.length ? .sea : .ocean)
                            .padding(.top, 2)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.checkbox)
            .help(file.wanted ? "Skip \(file.name)" : "Download \(file.name)")
            if file.wanted {
                Picker("Priority", selection: Binding(
                    get: { FilePriority(rawValue: file.priority) ?? .normal },
                    set: { model.changeFiles(.priority([file.id], $0), item: item) }
                )) {
                    ForEach(FilePriority.allCases, id: \.self) { Text($0.label).tag($0) }
                }.labelsHidden().controlSize(.small).frame(width: 78)
                    .accessibilityLabel("Priority for \(name.lastPathComponent)")
                    .help("Download high priority files first within this torrent")
            }
        }.padding(.vertical, 12)
    }
}

struct AddView: View {
    @Bindable var model: ClientModel
    @Environment(\.dismiss) private var dismiss
    @State private var category = ""
    @State private var match: MediaMatch?
    @State private var matching = false
    @State private var paused = false
    @State private var showTypes = false
    @State private var editLink = false
    @State private var file: URL?
    @FocusState private var editing: Bool

    private var release: String { file?.deletingPathExtension().lastPathComponent ?? ReleaseHint.magnetName(magnet) }
    private var magnet: String { model.addInput.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validLink: Bool {
        guard magnet.lowercased().hasPrefix("magnet:?"),
              let items = URLComponents(string: magnet)?.queryItems else { return false }
        return items.contains { $0.name.lowercased() == "xt" && ($0.value?.lowercased().hasPrefix("urn:") == true) }
    }

    private func description(_ hint: ReleaseHint, kind: LibraryKind) -> String {
        var parts = [match == nil ? "Detected" : "Matched", kind.title]
        if let year = match == nil ? hint.year : match?.year { parts.append(String(year)) }
        if kind == .tv {
            let seasons = match?.seasons ?? (hint.season.map { [$0] } ?? hint.pack)
            if !seasons.isEmpty {
                let marker = seasons.map { String(format: "S%02d", $0) }.joined(separator: " + ")
                parts.append(marker + (match?.episodes ?? hint.episodes).map { String(format: "E%02d", $0) }.joined())
            }
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 36)).foregroundStyle(Color.ocean.gradient)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add Torrent").font(.title2.bold())
                    Text("Paste a magnet link or choose a .torrent file.").foregroundStyle(Color.supporting)
                }
            }
            HStack {
                if let file {
                    Label(file.lastPathComponent, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Clear file", systemImage: "xmark.circle.fill") { self.file = nil; editing = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                } else if validLink && !editLink && !editing {
                    Label("Magnet link", systemImage: "link").foregroundStyle(Color.oceanInk)
                    Spacer()
                    Button("Edit Link") { editLink = true; editing = true }.buttonStyle(.link)
                } else {
                    TextField("Paste a magnet link", text: $model.addInput).focused($editing)
                        .textFieldStyle(.roundedBorder).controlSize(.large)
                }
                Button("Choose File…") {
                    let panel = NSOpenPanel()
                    if let torrent = UTType(filenameExtension: "torrent") { panel.allowedContentTypes = [torrent] }
                    if panel.runModal() == .OK { file = panel.url; model.addInput = "" }
                }.controlSize(.large)
            }
            if file == nil && !magnet.isEmpty && !validLink {
                Label("Paste the complete magnet link, including its torrent ID.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(Color.supporting)
            }
            ChoiceStrip(selection: $category, options: [.init("", "Automatic")] +
                        LibraryKind.allCases.map { .init($0.rawValue, $0.title, $0.symbol) })
            if file != nil || validLink {
                let hint = ReleaseHint(release)
                let kind = match?.kind ?? LibraryKind(rawValue: category) ?? hint.kind
                HStack(spacing: 12) {
                    Image(systemName: kind.symbol).font(.title2).foregroundStyle(Color.oceanInk)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(match?.title ?? (release.isEmpty ? "No display name" : hint.title)).font(.headline).lineLimit(1)
                        Text(description(hint, kind: kind)).foregroundStyle(Color.supporting).font(.callout).lineLimit(1)
                    }
                    Spacer()
                    if match != nil { Button("Reset") { match = nil; category = "" }.buttonStyle(.link) }
                    Button(match == nil ? "Match Title…" : "Edit Match…") { matching = true }
                }.padding(12).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                .sheet(isPresented: $matching) {
                    MatchEditor(model: model, name: release, initial: match, preferred: LibraryKind(rawValue: category)) {
                        match = $0
                        category = $0.kind.rawValue
                    }
                }
            }
            HStack {
                Toggle(file == nil ? "Start paused" : "Choose files before downloading", isOn: $paused)
                Spacer()
                if model.filterFiles {
                    Button("File types", systemImage: "line.3.horizontal.decrease.circle") { showTypes.toggle() }
                        .buttonStyle(.link)
                        .popover(isPresented: $showTypes) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Allowed file types").font(.headline)
                                Text(model.allowedTypes).textSelection(.enabled)
                                Text("To change individual files, select the torrent and open Files.")
                                    .foregroundStyle(Color.supporting)
                            }.frame(width: 260).padding(16)
                        }
                }
            }
            if file == nil && validLink && paused {
                Text("Resume the magnet to load its file list.").font(.callout).foregroundStyle(Color.supporting)
            }
            Divider()
            HStack(spacing: 10) {
                Label("Save in " + URL(fileURLWithPath: model.downloadPath, isDirectory: true).lastPathComponent,
                      systemImage: "folder").font(.callout).foregroundStyle(Color.supporting)
                    .lineLimit(1).truncationMode(.middle).help(model.downloadPath)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(paused ? "Add Paused" : "Add Torrent") {
                    do {
                        let source: Transmission.Source
                        if let file { source = .torrent(try Data(contentsOf: file)) }
                        else { source = .magnet(magnet) }
                        model.add(source, category: category, paused: paused, chooseFiles: paused && file != nil, match: match)
                    } catch { model.error = error.localizedDescription }
                }.disabled(!model.online || (file == nil && !validLink))
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 490).tint(.ocean).onAppear { editing = !validLink }
            .onChange(of: editing) { if !editing { editLink = false } }
            .onChange(of: model.addInput) { old, new in
                if validLink && !editLink && new.count - old.count > 20 { editing = false }
                if match != nil { match = nil; category = "" }
            }
            .onChange(of: file) { match = nil; category = "" }
            .onChange(of: category) { if category != match?.kind.rawValue { match = nil } }
            .onDisappear { model.addInput = "" }
    }
}
