import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

@MainActor @Observable
final class AuditModel {
    var automatic = UserDefaults.standard.bool(forKey: "scheduledFolderChecks")
    private(set) var proposals = [FolderAudit.Proposal]()
    private(set) var checked: Date?
    private(set) var failed = false
    private(set) var roots: FolderAudit.Roots?
    private(set) var scanning = false
    private(set) var applying = false
    var notice: String?
    var warnings = [String]()
    var busy: Bool { scanning || applying }
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?

    func stop() {
        timer?.cancel()
        work?.cancel()
    }

    func schedule(_ model: ClientModel) {
        timer?.cancel()
        UserDefaults.standard.set(automatic, forKey: "scheduledFolderChecks")
        guard automatic else { return }
        timer = Task(priority: .utility) {
            while !Task.isCancelled {
                if checked?.timeIntervalSinceNow ?? -.infinity < -21599 { scan(model) }
                do { try await Task.sleep(for: .seconds(21600)) } catch { return }
            }
        }
    }

    func scan(_ model: ClientModel) {
        guard !busy, model.online, !model.movies.isEmpty || !model.shows.isEmpty else { return }
        let config = model.auditRoots
        let paths = model.protectedLocations(model.items.map(\.transfer))
        scanning = true
        failed = false
        notice = nil
        warnings = []
        work = Task(priority: .utility) {
            defer { scanning = false }
            do {
                let report = try await FolderAudit().scan(config, protected: paths)
                guard !Task.isCancelled, config == model.auditRoots else { return }
                proposals = report.proposals
                checked = Date()
                roots = config
                warnings = report.warnings
                if report.skipped > 0 { notice = "\(report.skipped) recent or in-use items skipped" }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                proposals = []
                warnings = [error.localizedDescription]
            }
        }
    }

    func skip(_ row: FolderAudit.Proposal) {
        proposals.removeAll { $0.id == row.id }
        notice = "Skipped until the next scan"
    }

    func apply(_ review: FolderAudit.Review, model: ClientModel) {
        guard !busy, let roots else { return }
        applying = true
        work = Task(priority: .utility) {
            defer { applying = false }
            do {
                try await model.approve(review, roots: roots)
                proposals.removeAll { $0.id == review.proposal.id }
                notice = review.duplicates ? "Verified originals moved to the Trash" :
                    review.plan == nil ? "Renamed \(review.proposal.destination.lastPathComponent)" : "Copied media · Originals kept"
            } catch { model.error = error.localizedDescription }
        }
    }
}

struct OrganiseView: View {
    let model: ClientModel
    @Environment(\.openSettings) private var openSettings
    @MotionPreference private var reduceMotion
    @State private var selection: String?
    @State private var review: FolderAudit.Review?
    @State private var issue: String?
    @State private var manual = false
    @State private var confirmation: FolderAudit.Review?
    @State private var showWarnings = false
    private var audit: AuditModel { model.audit }
    private var configured: Bool { !model.movies.isEmpty || !model.shows.isEmpty }
    private struct PreviewKey: Equatable {
        let checked: Date?
        let row: FolderAudit.Proposal?
    }

    private var current: FolderAudit.Proposal? {
        guard audit.roots == model.auditRoots else { return nil }
        return audit.proposals.first { $0.id == selection }
    }

    private var hasResults: Bool {
        audit.roots == model.auditRoots && !audit.failed && !audit.proposals.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if hasResults {
                HStack(spacing: 0) {
                    inbox
                    Divider()
                    detail
                }
            } else {
                start
            }
            Divider()
            footer
        }
        .sheet(isPresented: $manual) { FolderReview(model: model) }
        .onChange(of: audit.proposals, initial: true) {
            if current == nil {
                selection = audit.proposals.first(where: { $0.action == .copy })?.id ?? audit.proposals.first?.id
            }
        }
        .task(id: PreviewKey(checked: audit.checked, row: current)) {
            review = nil
            issue = nil
            guard let row = current else { return }
            do {
                let value = try await FolderAudit().preview(row, protected: model.protectedLocations(model.items.map(\.transfer)))
                if !Task.isCancelled { review = value }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .confirmationDialog("Move the download originals to the Trash?",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            presenting: confirmation) { snapshot in
                Button("Verify and Move to Trash", role: .destructive) {
                    audit.apply(snapshot, model: model)
                }
        } message: { snapshot in
            Text("swiftTorrent will compare each file with its library copy first. Only identical files will leave \(snapshot.proposal.source.path).")
        }
    }

    private func folders() {
        model.preferences = .folders
        openSettings()
    }

    private var header: some View {
        HStack(spacing: 16) {
            Text("Organise").font(.system(size: 22, weight: .bold))
            Spacer()
            if hasResults {
                Button("Scan Again", systemImage: "arrow.clockwise") { audit.scan(model) }
                    .disabled(audit.busy || !model.online)
            }
            if configured {
                Button("Review Folder…", systemImage: "folder.badge.plus") { manual = true }
                    .disabled(!model.online || audit.busy)
            }
            Menu {
                Button("Choose Folders…", action: folders)
                Button("Seeding & Cleanup…") { model.preferences = .cleanup; openSettings() }
                Divider()
                Button("Copy Completed Torrents") { model.organizeCompleted() }
                    .disabled(!configured || !model.online || model.processingMedia || audit.busy)
                Text(model.autoCopy ? "Copy on completion is on" : "Copy on completion is off")
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Folders, cleanup and completed torrents").accessibilityLabel("Organise options")
        }.buttonStyle(.plain).padding(.horizontal, 24).frame(height: 74).background(WindowDragGestureArea())
    }

    private var start: some View {
        let checked = audit.roots == model.auditRoots
        let problem = audit.failed || (checked && !audit.warnings.isEmpty)
        return VStack(spacing: 14) {
            if audit.scanning {
                ProgressView()
                Text("Checking folders…").font(.title2.bold())
            } else {
                Image(systemName: !configured ? "folder.badge.plus" : problem ? "exclamationmark.triangle" :
                        checked ? "checkmark.circle.fill" : "folder.badge.magnifyingglass")
                    .font(.system(size: 46)).foregroundStyle(problem ? Color.orange : checked ? .sea : .oceanInk)
                Text(!configured ? "Where do you keep your media?" : problem ? "Some folders need attention" :
                        checked ? "Nothing left to review" : "Find downloads to organise")
                    .font(.title2.bold())
                Text(!configured ? "Choose a Movies or TV Shows folder so swiftTorrent knows where to copy finished downloads." :
                        problem ? audit.warnings.first ?? "" :
                        checked ? "Scan again to include new downloads and skipped suggestions." :
                        "Look for finished downloads and folder names to tidy up. You approve each change.")
                    .frame(maxWidth: 380).foregroundStyle(Color.supporting).multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Button(!configured ? "Choose Folders…" : checked ? "Scan Again" : "Scan Folders") {
                    if configured { audit.scan(model) } else { folders() }
                }.controlSize(.large).buttonStyle(.borderedProminent).tint(.actionFill)
                    .disabled(configured && (!model.online || audit.busy)).padding(.top, 5)
                if configured && problem { Button("Check Folder Settings…", action: folders).buttonStyle(.link) }
            }
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inbox: some View {
        let downloads = audit.proposals.filter { $0.action == .copy }
        let renames = audit.proposals.filter { $0.action == .rename }
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach([FolderAudit.Proposal.Action.copy, .rename], id: \.self) { action in
                        let rows = action == .copy ? downloads : renames
                        if !rows.isEmpty {
                            HStack {
                                Text(action == .copy ? "Check downloads" : "Rename folders")
                                Spacer()
                                Text("\(rows.count)").monospacedDigit()
                            }.font(.callout.bold()).foregroundStyle(Color.supporting)
                                .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 6)
                            ForEach(rows) { row in
                                Button { selection = row.id } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: row.kind.symbol).font(.system(size: 16))
                                            .foregroundStyle(selection == row.id ? Color.oceanInk : .supporting).frame(width: 21)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(row.displayName).fontWeight(.semibold)
                                            Text(row.subtitle).font(.callout).foregroundStyle(Color.supporting)
                                        }.lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    }.padding(11).background(selection == row.id ? Color.queueHighlight : .clear,
                                        in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(row.source.path)
                                    .accessibilityAddTraits(selection == row.id ? .isSelected : [])
                                    .id(row.id)
                            }
                        }
                    }
                }.padding(.horizontal, 10).padding(.bottom, 15)
            }
            .focusable().focusEffectDisabled()
            .onMoveCommand { direction in
                guard !audit.busy, direction == .up || direction == .down else { return }
                let rows = downloads + renames
                guard let index = rows.firstIndex(where: { $0.id == selection }) else { return }
                let next = index + (direction == .up ? -1 : 1)
                if rows.indices.contains(next) { selection = rows[next].id }
            }
            .onChange(of: selection) {
                if let selection { scroll.scrollTo(selection) }
            }
        }.frame(minWidth: 210, idealWidth: 245, maxWidth: 275)
            .background(.primary.opacity(0.022)).disabled(audit.busy)
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if let row = current {
                if let review, review.proposal == row {
                    ChangePreview(review: review)
                        .id(row.id)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(x: 10)))
                    Divider()
                    HStack(spacing: 12) {
                        if audit.busy {
                            ProgressView().controlSize(.small)
                            Text(audit.scanning ? "Scanning…" : review.duplicates ? "Comparing files…" :
                                    review.plan == nil ? "Renaming…" : "Copying files…")
                        } else {
                            Button(review.duplicates ? "Keep Both" : "Skip") { audit.skip(row) }
                                .help("Hide until the next scan")
                        }
                        Spacer()
                        Button(review.duplicates ? "Verify & Move to Trash…" : row.action == .copy ? "Copy to \(row.kind.title)" : "Rename Folder") {
                            if review.duplicates { confirmation = review }
                            else { audit.apply(review, model: model) }
                        }.buttonStyle(.borderedProminent).tint(review.duplicates ? Color(nsColor: .systemRed) : .actionFill)
                            .disabled(audit.busy || !model.online)
                    }.controlSize(.large).padding(.horizontal, 22).frame(height: 68)
                } else if let issue {
                    ContentUnavailableView {
                        Label("Can’t review this item", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(issue)
                    } actions: {
                        Button("Skip") { audit.skip(row) }.disabled(audit.busy)
                    }
                } else { ProgressView() }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.19), value: review?.proposal.id)
    }

    private var footer: some View {
        @Bindable var state = audit
        return HStack(spacing: 12) {
            Toggle("Scan every 6 hours", isOn: $state.automatic).toggleStyle(.switch).controlSize(.small)
                .disabled(!configured && !audit.automatic)
                .onChange(of: audit.automatic) { audit.schedule(model) }.help("You approve each change.")
            Spacer(minLength: 0)
            if let message = model.processingMedia ? model.mediaStatus : audit.notice ?? model.mediaStatus {
                Text(message).lineLimit(2).help(message)
            } else if let date = audit.checked, audit.roots == model.auditRoots {
                Text("Last scan \(date.formatted(date: .abbreviated, time: .shortened))")
            }
            if !audit.warnings.isEmpty {
                Button("Scan issues (\(audit.warnings.count))") { showWarnings.toggle() }
                    .popover(isPresented: $showWarnings) {
                        ScrollView { Text(audit.warnings.joined(separator: "\n")).padding() }.frame(width: 340, height: 160)
                    }
            }
        }.font(.callout).foregroundStyle(Color.supporting).padding(.horizontal, 20).frame(height: 48)
    }
}

private extension FolderAudit.Proposal {
    var displayName: String {
        if action == .copy { return ReleaseHint(source.lastPathComponent).title }
        if destination.lastPathComponent.hasPrefix("Season ") { return source.deletingLastPathComponent().lastPathComponent }
        return destination.lastPathComponent
    }

    var subtitle: String {
        if action == .rename, destination.lastPathComponent.hasPrefix("Season ") {
            return source.lastPathComponent + " → " + destination.lastPathComponent
        }
        return source.lastPathComponent
    }
}

/// A preview shows the two locations first. Exact paths and manifests are
/// available without making long release names the primary navigation.
private struct ChangePreview: View {
    let review: FolderAudit.Review
    @State private var expanded = false
    private var row: FolderAudit.Proposal { review.proposal }
    private var destination: URL { review.plan?.destination ?? row.destination }

    private var title: String {
        if review.duplicates { return "Possible duplicate" }
        return row.action == .rename ? "Rename this folder?" : "Add to your library?"
    }

    private var explanation: String {
        if review.duplicates {
            return "Names and sizes match. We’ll compare the contents before moving any download copies to the Trash."
        }
        guard let plan = review.plan else { return "The folder stays in place. Other apps may need its new path." }
        let count = plan.entries.count - review.existing
        let change = count == 1 ? "Copy 1 file" : "Copy \(count) files"
        if review.existing > 0 { return "\(change) and check \(review.existing) existing files. Originals stay in Downloads." }
        return "\(change). The originals stay in Downloads."
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                HStack(alignment: .top, spacing: 10) {
                    location(row.source, title: row.action == .rename ? "Current name" : "Downloads",
                             folder: row.folder, symbol: row.action == .rename ? "folder" : "arrow.down")
                    Image(systemName: review.duplicates ? "magnifyingglass" : "arrow.right")
                        .font(.system(size: 22, weight: .medium)).foregroundStyle(Color.supporting)
                        .frame(width: 32, height: 78).accessibilityHidden(true)
                    location(destination, title: row.action == .rename ? "New name" : row.kind.title,
                             folder: true, symbol: row.action == .rename ? "pencil" : row.kind.symbol)
                }.padding(.vertical, 22)
                Text(explanation).foregroundStyle(Color.supporting).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 400)
                Divider().padding(.top, 20).padding(.bottom, 13)
                DisclosureGroup(review.plan == nil ? "Full folder paths" : "Files and locations", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        fullPath(row.source, title: review.duplicates ? "Download copy" : "From")
                        fullPath(destination, title: review.duplicates ? "Library copy" : "To")
                        if let plan = review.plan {
                            Divider()
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(plan.entries, id: \.input) { file in
                                    let relative = String(file.output.path.dropFirst(destination.path.count + 1))
                                    Label(relative, systemImage: "doc").lineLimit(2).truncationMode(.middle)
                                        .help(file.input.path).textSelection(.enabled)
                                }
                            }
                        }
                    }.font(.callout).padding(.top, 12).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: 520)
            }.frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 24)
        }
    }

    private func location(_ url: URL, title: String, folder: Bool, symbol: String) -> some View {
        VStack(spacing: 5) {
            if folder {
                Image(nsImage: NSWorkspace.shared.icon(for: .folder))
                    .resizable().interpolation(.high).scaledToFit().frame(width: 78, height: 78)
                    .overlay {
                        Image(systemName: symbol).font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Color.black.opacity(0.34)).offset(y: 6)
                    }.accessibilityHidden(true)
            } else {
                Image(systemName: "film.stack.fill").font(.system(size: 46)).frame(height: 78)
                    .foregroundStyle(Color.oceanInk).accessibilityHidden(true)
            }
            Text(title).font(.callout).foregroundStyle(Color.supporting)
            Text(url.lastPathComponent).font(.body.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).help(url.path)
    }

    private func fullPath(_ url: URL, title: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(Color.supporting)
            Text(url.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
