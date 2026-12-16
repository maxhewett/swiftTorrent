import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

@MainActor @Observable
final class AuditModel {
    var automatic = UserDefaults.standard.bool(forKey: "scheduledFolderChecks")
    private(set) var proposals = [FolderAudit.Proposal]()
    private(set) var checked: Date?
    private(set) var approved = 0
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
            } catch { if !Task.isCancelled { warnings = [error.localizedDescription] } }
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
                approved += 1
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
    @State private var confirm = false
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Organise").font(.system(size: 22, weight: .bold))
                    Group {
                        if audit.scanning { Text("Checking folders…") }
                        else if let date = audit.checked { Text("Checked \(date.formatted(date: .abbreviated, time: .shortened))") }
                        else { Text("Review local downloads and library folders") }
                    }.font(.callout).foregroundStyle(Color.supporting).lineLimit(1)
                }
                Spacer()
                Button("Folders…", systemImage: "folder.badge.gearshape") {
                    model.preferences = .folders
                    openSettings()
                }.buttonStyle(.plain)
                Menu("More") {
                    Button("Review Folder…") { manual = true }.disabled(!configured || !model.online)
                    Button("Copy Completed Torrents") { model.organizeCompleted() }
                        .disabled(!configured || !model.online || model.processingMedia)
                    Divider()
                    Text(model.autoCopy ? "Copy on completion is on" : "Copy on completion is off")
                    Button("Download Cleanup Settings…") {
                        model.preferences = .transfers
                        openSettings()
                    }
                }.fixedSize().disabled(audit.busy)
                Button { audit.scan(model) } label: {
                    Label("Scan Now", systemImage: "arrow.triangle.2.circlepath")
                        .symbolEffect(.rotate, isActive: audit.scanning && !reduceMotion)
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(audit.busy || !configured || !model.online)
            }.padding(.horizontal, 22).frame(height: 74).background(WindowDragGestureArea())
            Divider()
            if !configured {
                ContentUnavailableView("Choose media folders", systemImage: "folder.badge.plus",
                    description: Text("Open Folders and choose a movie or TV destination to start reviewing downloads."))
            } else if audit.roots != model.auditRoots || audit.proposals.isEmpty {
                ContentUnavailableView {
                    Label(audit.roots == model.auditRoots ? "No suggestions" : "Check your folders", systemImage: "folder.badge.magnifyingglass")
                } description: {
                    Text("Scan for older releases in Downloads, inconsistent movie and show names, and season folders such as S01. Review every change before it happens.")
                } actions: {
                    Button("Review a Folder…") { manual = true }.disabled(!model.online || audit.busy)
                }
            } else {
                HStack(spacing: 0) {
                    inbox.animation(reduceMotion ? nil : .settle, value: audit.proposals.count)
                    Divider()
                    detail.animation(reduceMotion ? nil : .settle, value: selection)
                }
            }
            Divider()
            footer
        }
        .sheet(isPresented: $manual) { FolderReview(model: model) }
        .onChange(of: audit.proposals, initial: true) {
            if current == nil { selection = audit.proposals.first?.id }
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
    }

    private var inbox: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach([FolderAudit.Proposal.Action.copy, .rename], id: \.self) { action in
                    let rows = audit.proposals.filter { $0.action == action }
                    if !rows.isEmpty {
                        HStack {
                            Text(action == .copy ? "Downloads" : "Folder names")
                            Spacer()
                            Text("\(rows.count)").monospacedDigit()
                        }.font(.callout.bold()).foregroundStyle(Color.supporting).padding(.horizontal, 10).padding(.top, 15).padding(.bottom, 4)
                        ForEach(rows) { row in
                            Button {
                                withAnimation(reduceMotion ? nil : .settle) { selection = row.id }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: row.kind.symbol).foregroundStyle(Color.oceanInk).frame(width: 20)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(row.source.lastPathComponent).fontWeight(.medium)
                                        Text(row.destination.lastPathComponent).font(.callout).foregroundStyle(Color.supporting)
                                    }.lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }.padding(10).background(Color.ocean.opacity(selection == row.id ? 0.12 : 0),
                                                          in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(row.id).accessibilityAddTraits(selection == row.id ? .isSelected : [])
                        }
                    }
                }
            }.padding(.horizontal, 10).padding(.bottom, 15)
        }.frame(minWidth: 235, idealWidth: 280, maxWidth: 320).background(.primary.opacity(0.02)).disabled(audit.busy)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let row = current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        HStack(spacing: 10) {
                            Image(systemName: row.action == .copy ? "arrow.down.doc.fill" : "folder.fill")
                                .font(.title2).foregroundStyle(Color.oceanInk)
                                .symbolEffect(.bounce, value: reduceMotion ? "" : row.id)
                            Text(row.action == .copy ? "Review download" : "Rename folder").font(.title2.bold())
                            Spacer()
                            Button("Skip") { audit.skip(row) }.disabled(audit.busy).help("Hide until the next scan")
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            path(row.source, title: row.action == .copy ? "Download" : "Current name")
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.down").font(.callout.bold()).foregroundStyle(Color.oceanInk)
                                Rectangle().fill(Color.ocean.opacity(0.16)).frame(height: 1)
                            }
                            path(review?.plan?.destination ?? row.destination, title: row.action == .copy ? "Library" : "New name")
                        }.padding(14).background(Color.ocean.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                        Divider()
                        if let issue { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Color.supporting) }
                        else if let review, review.proposal == row {
                            if let plan = review.plan {
                                Text("\(plan.entries.count) files  ·  \(review.existing) already present").font(.headline)
                                LazyVStack(alignment: .leading, spacing: 7) {
                                    ForEach(plan.entries, id: \.input) { file in
                                        Label(String(file.output.path.dropFirst(plan.destination.path.count + 1)), systemImage: "doc")
                                            .font(.callout).lineLimit(2).truncationMode(.middle).help(file.input.path)
                                    }
                                }
                            } else {
                                Text("Everything inside stays together. Update external library paths after renaming.")
                                    .foregroundStyle(Color.supporting)
                            }
                        } else { ProgressView().controlSize(.small) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
                }.id(row.id)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 12)))
                if let review, review.proposal == row {
                    Divider()
                    HStack {
                        Text(review.duplicates ? "Only byte-identical originals can be trashed." :
                            row.action == .copy ? "Originals stay in Downloads." : "Existing folders won’t be merged.")
                            .font(.callout).foregroundStyle(Color.supporting).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if audit.applying { ProgressView().controlSize(.small) }
                        Button(review.duplicates ? "Verify & Trash…" : row.action == .copy ? "Copy Files" : "Rename Folder") {
                            if review.duplicates { confirm = true }
                            else { audit.apply(review, model: model) }
                        }.controlSize(.large).buttonStyle(.borderedProminent).disabled(audit.busy || !model.online)
                        .confirmationDialog("Verify the listed files and move the download originals to the Trash?",
                            isPresented: $confirm, presenting: review) { item in
                                Button("Verify and Move to Trash", role: .destructive) { audit.apply(item, model: model) }
                            } message: { _ in Text(row.source.path) }
                    }.padding(18)
                }
            } else { Spacer() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func path(_ url: URL, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(Color.supporting).font(.callout)
            Text(url.lastPathComponent).font(.headline).textSelection(.enabled)
            Text(url.deletingLastPathComponent().path).lineLimit(1).truncationMode(.middle)
                .font(.callout).foregroundStyle(Color.supporting).help(url.path)
        }
    }

    private var footer: some View {
        @Bindable var state = audit
        return HStack(spacing: 14) {
            Toggle("Check every 6 hours", isOn: $state.automatic).toggleStyle(.switch).controlSize(.small)
                .disabled(!configured && !audit.automatic)
                .onChange(of: audit.automatic) { audit.schedule(model) }.help("Checks only. You approve each change.")
            Spacer(minLength: 0)
            if audit.approved > 0 && audit.notice != nil {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.sea)
                    .symbolEffect(.bounce, value: reduceMotion ? 0 : audit.approved)
            }
            Text(audit.notice ?? model.mediaStatus ?? "Each suggestion needs your approval.")
                .foregroundStyle(Color.supporting).font(.callout).lineLimit(2)
            if !audit.warnings.isEmpty {
                Button("Scan issues (\(audit.warnings.count))") { showWarnings.toggle() }
                    .popover(isPresented: $showWarnings) {
                        ScrollView { Text(audit.warnings.joined(separator: "\n")).padding() }.frame(width: 340, height: 160)
                    }
            }
        }.padding(.horizontal, 20).frame(height: 56)
    }
}
