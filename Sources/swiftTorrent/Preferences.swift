import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

struct TransferSettings: Equatable {
    var downloads = ""
    var movies = ""
    var shows = ""
    var automatic = false
    var limit = 5
    var limitSeeding = false
    var target = "2"
    var cleanup = SeedCleanup()
    var reduceMotion = false
    var dock: DockSettings
    var filterFiles: Bool
    var allowedTypes: String

    var ratio: Double? {
        guard limitSeeding else { return 0 }
        let number = target.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(number), value.isFinite, value > 0 else { return nil }
        return value
    }

    var validation: String? {
        if downloads.isEmpty { return "Choose a download folder in Folders." }
        if ratio == nil { return "Set a positive ratio in Seeding & Cleanup." }
        if filterFiles && AllowedFileTypes(allowedTypes) == nil { return "Check the file extensions in Transfers." }
        if automatic && movies.isEmpty && shows.isEmpty { return "Choose a Movies or TV Shows destination in Folders." }
        return nil
    }

    var canSave: Bool { validation == nil }

    @MainActor init(_ model: ClientModel) {
        filterFiles = model.filterFiles
        allowedTypes = model.allowedTypes
        dock = model.dock.settings
        downloads = model.downloadPath
        movies = model.movies
        shows = model.shows
        automatic = model.autoCopy
        limit = model.limit
        cleanup = model.cleanup
        limitSeeding = model.seedRatio > 0
        if limitSeeding { target = model.seedRatio.formatted(.number.grouping(.never)) }
        reduceMotion = UserDefaults.standard.bool(forKey: "reduceMotion")
    }
}

struct Preferences: View {
    enum Page: String, CaseIterable {
        case transfers = "Transfers", folders = "Folders", cleanup = "Seeding & Cleanup", appearance = "Dock & Motion"
        case clients = "Download Client", artwork = "Sonarr & Radarr", sab = "SABnzbd", web = "Web UI"

        var icon: String {
            switch self {
            case .transfers: "arrow.down.circle.fill"
            case .folders: "folder.fill"
            case .cleanup: "arrow.up.circle.fill"
            case .appearance: "rectangle.bottomthird.inset.filled"
            case .clients: "point.3.connected.trianglepath.dotted"
            case .artwork: "photo.stack.fill"
            case .web: "globe"
            case .sab: "arrow.down.square.fill"
            }
        }

        var color: Color {
            switch self {
            case .transfers: .actionFill
            case .folders: .cyan
            case .cleanup: .sea
            case .appearance: .purple
            case .clients: .teal
            case .artwork: .indigo
            case .web: .indigo
            case .sab: .orange
            }
        }
    }

    @Bindable var model: ClientModel
    @State private var draft: TransferSettings
    @State private var saved: TransferSettings
    @State private var saving = false
    @State private var editingTypes = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @MotionPreference private var reduceMotion
    @Namespace private var navigation

    init(model: ClientModel) {
        self.model = model
        let snapshot = TransferSettings(model)
        _draft = State(initialValue: snapshot)
        _saved = State(initialValue: snapshot)
    }

    private var version: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
        return value.replacingOccurrences(of: "-beta.", with: " Beta ")
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    AppMark(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("swiftTorrent").font(.system(size: 16, weight: .bold))
                        Text(version)
                            .font(.caption).foregroundStyle(Color.supporting)
                    }
                }.padding(.leading, 5).padding(.top, 46).padding(.bottom, 10)
                    .background(WindowDragGestureArea())
                groupTitle("General")
                pageLink(.transfers)
                pageLink(.folders)
                pageLink(.cleanup)
                pageLink(.appearance)
                pageLink(.web)
                groupTitle("Integrations").padding(.top, 16)
                pageLink(.clients)
                pageLink(.artwork)
                pageLink(.sab)
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(model.online ? Color.sea : .orange).frame(width: 7, height: 7)
                    Text(model.connection).lineLimit(1).font(.caption).foregroundStyle(Color.supporting)
                }.padding(.horizontal, 10).padding(.bottom, 18)
            }
            .padding(.horizontal, 11).frame(width: 210)
            .background(.primary.opacity(0.036))
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(model.preferences.rawValue).font(.system(size: 23, weight: .bold))
                    Spacer()
                }.padding(.horizontal, 28).frame(height: 74)
                    .background(WindowDragGestureArea())
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch model.preferences {
                        case .transfers: transfers
                        case .folders: folders
                        case .cleanup: cleanup
                        case .appearance: appearance
                        case .clients: ClientSetup(model: model)
                        case .artwork: PosterSetup(artwork: model.artwork)
                        case .web: WebSetup(web: model.web) { model.preferences = .clients }
                        case .sab: SABSetup(sab: model.sab)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.vertical, 3).padding(.bottom, 20)
                    .disabled(saving)
                }.id(model.preferences)
                if saved != draft {
                    Divider()
                    HStack(spacing: 12) {
                        Text(error ?? draft.validation ?? "Unsaved changes")
                            .font(.callout).foregroundStyle(error == nil ? Color.secondary : .orange)
                            .lineLimit(2).help(error ?? "")
                        Spacer()
                        if saving { ProgressView().controlSize(.small) }
                        Button("Revert") { draft = saved; error = nil }
                        Button("Save Changes") { save() }
                            .buttonStyle(.borderedProminent).keyboardShortcut("s")
                            .disabled(!draft.canSave || !model.online)
                    }
                    .disabled(saving).padding(.horizontal, 24).frame(height: 58)
                }
            }
        }
        .background(Color.panel)
        .tint(.ocean)
        .onAppear { reload() }
        .onChange(of: model.online) { if model.online && saved == draft { reload() } }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.supporting)
            .padding(.horizontal, 10).padding(.bottom, 3)
    }

    private func pageLink(_ page: Page) -> some View {
        let selected = model.preferences == page
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { model.preferences = page }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.icon).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white).frame(width: 23, height: 23)
                    .background(page.color.gradient, in: RoundedRectangle(cornerRadius: 6))
                Text(page.rawValue).fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 9).frame(height: 36)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9).fill(Color.ocean.opacity(0.13))
                        .matchedGeometryEffect(id: "page", in: navigation)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var transfers: some View {
        SettingsGroup("Download queue") {
            SettingRow("Active downloads", "Additional transfers wait in the queue.") {
                Stepper(value: $draft.limit, in: 1...100) {
                    Text("\(draft.limit)").font(.body.monospacedDigit().weight(.medium))
                }.fixedSize().accessibilityLabel("Active downloads")
            }
        }
        SettingsGroup("Torrent files") {
            SettingRow("Limit file types", "Choose which files to download in new torrents. You can change individual files later.") {
                Toggle("Limit file types", isOn: $draft.filterFiles).labelsHidden().toggleStyle(.switch)
            }
            if draft.filterFiles {
                Divider()
                FileTypeOptions(value: $draft.allowedTypes, editing: $editingTypes)
            }
        }
    }

    @ViewBuilder private var cleanup: some View {
        SettingsGroup("Seeding") {
            SettingRow("Limit seeding", "Stop uploading when a transfer reaches its target ratio.") {
                Toggle("Limit seeding", isOn: $draft.limitSeeding).labelsHidden().toggleStyle(.switch)
            }
            if draft.limitSeeding {
                Divider()
                SettingRow("Target ratio", draft.ratio == nil ? "Enter a number greater than zero." : "A ratio of 1 means you uploaded as much as you downloaded.") {
                    TextField("Ratio", text: $draft.target).textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing).frame(width: 74)
                }
            }
        }
        SettingsGroup("Remove completed torrents from the queue") {
            if draft.limitSeeding {
                SettingRow("At the target ratio", "Downloaded files stay on disk.") {
                    Toggle("Remove at ratio", isOn: $draft.cleanup.removeAtRatio).labelsHidden().toggleStyle(.switch)
                }
                Divider()
            }
            SettingRow("After a set time", "Only time spent seeding counts. Downloaded files stay on disk.") {
                Toggle("Remove after seeding", isOn: Binding(get: { draft.cleanup.minutes > 0 },
                    set: { draft.cleanup.minutes = $0 ? 120 : 0 })).labelsHidden().toggleStyle(.switch)
            }
            if draft.cleanup.minutes > 0 {
                Divider()
                SettingRow("Seeding time", "If both rules are on, the first one reached clears the torrent.") {
                    Stepper("\(draft.cleanup.minutes) min", value: $draft.cleanup.minutes, in: 1...525600, step: 15)
                }
            }
        }
    }

    @ViewBuilder private var appearance: some View {
        SettingsGroup("Dock icon") {
            SettingRow("Active download badge", "Count downloading torrents and Usenet jobs.") {
                Toggle("Active download badge", isOn: $draft.dock.badge).labelsHidden().toggleStyle(.switch)
            }
            Divider()
            SettingRow("Transfer overlay", "Show current speeds or time remaining.") {
                Toggle("Transfer overlay", isOn: $draft.dock.overlay).labelsHidden().toggleStyle(.switch)
            }
            if draft.dock.overlay {
                Divider()
                SettingRow("Overlay content", "Use the combined speeds of all transfers.") {
                    Picker("Overlay content", selection: $draft.dock.metric) {
                        Text("Download and upload").tag(DockReading.Metric.both)
                        Text("Download").tag(DockReading.Metric.download)
                        Text("Upload").tag(DockReading.Metric.upload)
                        Text("Time remaining").tag(DockReading.Metric.eta)
                    }.labelsHidden().frame(width: 190)
                }
                Divider()
                SettingRow("Overlay style", "Automatic follows the Mac’s appearance.") {
                    Picker("Overlay style", selection: $draft.dock.style) {
                        ForEach(DockSettings.Style.allCases, id: \.self) { style in
                            Text(style == .auto ? "Automatic" : style.rawValue.capitalized).tag(style)
                        }
                    }.labelsHidden().frame(width: 190)
                }
            }
        }
        SettingsGroup("Appearance") {
            SettingRow("Reduce motion", "Disable transitions here or use Reduce Motion in macOS.") {
                Toggle("Reduce motion", isOn: $draft.reduceMotion).labelsHidden().toggleStyle(.switch)
            }
        }
    }

    @ViewBuilder private var folders: some View {
        SettingsGroup("New transfers") {
            directory("Downloads", $draft.downloads, required: true)
        }
        SettingsGroup("Media destinations") {
            directory("Movies", $draft.movies)
            Divider()
            directory("TV shows", $draft.shows)
            Divider()
            SettingRow("Copy completed media", "Sort finished torrents into movie and season folders. Leave off if Sonarr or Radarr imports them.") {
                Toggle("Copy completed media", isOn: $draft.automatic).labelsHidden().toggleStyle(.switch)
            }
        }
        SettingsGroup("Existing downloads") {
            SettingRow("Review and organise", "Check for finished downloads, duplicate files and folder names.") {
                Button("Open Organise") {
                    model.showOrganiser = true
                    openWindow(id: "main")
                    dismiss()
                }.disabled(!model.online || draft != saved)
            }
        }
        if draft.automatic && draft.movies.isEmpty && draft.shows.isEmpty {
            Label("Choose a movie or TV folder to enable copying.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).font(.callout)
        }
    }

    private func directory(_ title: String, _ folder: Binding<String>, required: Bool = false) -> some View {
        let path = folder.wrappedValue
        return HStack(spacing: 12) {
            Image(systemName: "folder.fill").font(.system(size: 23))
                .foregroundStyle(path.isEmpty ? Color.secondary.opacity(0.55) : .cyan)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(path.isEmpty ? "No folder selected" : (path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.supporting)
                    .font(.callout).help(path).textSelection(.enabled)
            }
            Spacer(minLength: 2)
            if !path.isEmpty {
                Menu {
                    Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    if !required { Button("Clear Selection") { folder.wrappedValue = "" } }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Folder actions")
            }
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path) }
                if panel.runModal() == .OK, let url = panel.url { folder.wrappedValue = url.path }
            }
        }.padding(.vertical, 13)
    }

    private func reload() {
        saved = TransferSettings(model)
        draft = saved
        error = nil
    }

    private func save() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.applySettings(draft)
                saved = draft
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15)
                .background(scheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.85),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.085)))
        }
    }
}

struct SettingRow<Accessory: View>: View {
    let title: String
    let note: String
    let accessory: Accessory
    init(_ title: String, _ note: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.note = note
        self.accessory = accessory()
    }
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(note).font(.callout).foregroundStyle(Color.supporting).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 2)
            accessory
        }.padding(.vertical, 14)
    }
}

private struct FileTypeOptions: View {
    @Binding var value: String
    @Binding var editing: Bool

    private enum Preset: String, CaseIterable {
        case media = "All media and NFO"
        case video = "Video and subtitles"
        case audio = "Audio"
        var extensions: String {
            switch self {
            case .media: AllowedFileTypes.media
            case .video: "mkv, mp4, m4v, avi, mov, webm, ts, m2ts, srt, vtt, ass, ssa, sub, idx, sup"
            case .audio: "aac, flac, m4a, m4b, mp3, ogg, opus, wav"
            }
        }
    }

    var body: some View {
        let types = AllowedFileTypes(value)
        let current = Preset.allCases.first { AllowedFileTypes($0.extensions) == types }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Download").fontWeight(.medium)
                Spacer()
                Menu(current?.rawValue ?? "Custom") {
                    ForEach(Preset.allCases, id: \.self) { preset in
                        Button(preset.rawValue) { value = preset.extensions; editing = false }
                    }
                    Divider()
                    Button("Customise…") { editing = true }
                }.fixedSize()
            }
            DisclosureGroup("Allowed extensions (\(types?.extensions.count ?? 0))", isExpanded: $editing) {
                TextField("mkv, mp4, srt", text: $value, axis: .vertical)
                    .accessibilityLabel("Allowed extensions")
                    .lineLimit(2...5).textFieldStyle(.roundedBorder).padding(.top, 7)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if types == nil {
                Label("Separate extensions with commas or spaces. Leave out wildcards and paths.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).font(.callout)
            } else {
                Text("If no files match, the torrent pauses so you can choose files.")
                    .font(.callout).foregroundStyle(Color.supporting)
            }
        }.padding(.vertical, 14)
    }
}
