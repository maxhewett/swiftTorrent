import SwiftUI
import TorrentKit

struct SABSetup: View {
    let sab: SABModel
    @State private var address = ""
    @State private var key = ""
    @State private var error: String?
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let base = sab.base {
                SettingsGroup("Connected server") {
                    SettingRow(base.host() ?? "SABnzbd", base.absoluteString) {
                        Button(editing ? "Cancel" : "Edit") {
                            address = base.absoluteString
                            key = ""
                            error = nil
                            editing.toggle()
                        }
                    }
                    Divider()
                    SettingRow("Disconnect", "Removes the saved key. Jobs continue on the server.") {
                        Button("Disconnect", role: .destructive) { configure(nil) }
                    }
                }
            }
            if sab.base == nil || editing {
                SettingsGroup("Server connection") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
                        GridRow {
                            Text("Server URL")
                            TextField("http://localhost:8080", text: $address)
                        }
                        GridRow {
                            Text("API key")
                            SecureField("Full API key", text: $key)
                        }
                    }.textFieldStyle(.roundedBorder).padding(.vertical, 16)
                    Divider()
                    SettingRow("Save in Keychain", "Copy the API key from General in SABnzbd. The NZB key only allows uploads.") {
                        Button("Test & Save") { configure(address) }.buttonStyle(.borderedProminent)
                            .disabled(address.isEmpty || key.isEmpty)
                    }
                }
                Text("Include any URL prefix. Use HTTPS outside a trusted network.").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Select SABnzbd under Usenet to view jobs and add NZBs. The queue refreshes while you’re viewing it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message = error ?? sab.problem {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .disabled(sab.busy)
        .task { await sab.restore() }
    }

    private func configure(_ url: String?) {
        Task {
            do {
                try await sab.configure(address: url, key: key)
                error = nil
                editing = false
                key = ""
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SABView: View {
    let model: ClientModel
    @Bindable var sab: SABModel
    @Environment(\.openSettings) private var openSettings
    @State private var removal: SABJob?
    @State private var search = ""
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let problem = sab.problem {
                HStack {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Spacer()
                    Button("Settings", action: setup)
                }.padding(14)
            }
            if let queue = sab.snapshot {
                summary(queue)
                Divider()
                jobs(queue).frame(maxHeight: .infinity)
            } else if sab.busy || sab.refreshing {
                ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sab.base == nil {
                ContentUnavailableView {
                    Label("Connect SABnzbd", systemImage: "arrow.down.square")
                } description: {
                    Text("Manage your Usenet queue from this Mac. Downloads stay on your server.")
                } actions: {
                    Button("Set Up Server…", action: setup).buttonStyle(.borderedProminent)
                }.frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView("Queue unavailable", systemImage: "network.slash")
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await sab.refresh() }
        }
        .task(id: sab.connectionID) { await sab.observeQueue() }
        .onChange(of: sab.connectionID) { removal = nil; search = "" }
        .confirmationDialog("Remove this job from SABnzbd?",
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            presenting: removal) { job in
            Button("Remove Job", role: .destructive) { sab.run(.remove(job)) }
        } message: { job in Text("\(job.filename)\nDownloaded files will be kept.") }
        .alert("SABnzbd", isPresented: Binding(get: { sab.actionError != nil }, set: { if !$0 { sab.actionError = nil } })) {
            Button("OK") { sab.actionError = nil }
        } message: { Text(sab.actionError ?? "") }
        .overlay {
            if dropping && sab.base != nil {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.ocean, lineWidth: 2)
                    .background(Color.ocean.opacity(0.06)).padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL, url.pathExtension.lowercased() == "nzb",
                  sab.base != nil, !sab.busy else { return false }
            sab.run(.upload(url))
            return true
        } isTargeted: { dropping = $0 }
    }

    private func setup() {
        model.preferences = .sab
        openSettings()
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SABnzbd").font(.system(size: 22, weight: .bold))
                if let base = sab.base {
                    Link(base.host() ?? "Open Server", destination: base).font(.callout).lineLimit(1)
                }
            }
            Spacer()
            if sab.base != nil {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Search jobs", text: $search).textFieldStyle(.plain)
                        .onExitCommand { search = "" }
                    if !search.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }.foregroundStyle(.secondary).padding(.horizontal, 10)
                    .frame(width: 188, height: 31).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await sab.refresh() } }
                    .buttonStyle(.plain).labelStyle(.iconOnly).keyboardShortcut("r")
                    .help("Refresh queue").disabled(sab.refreshing || sab.busy)
                Button("Server Settings", systemImage: "gearshape", action: setup)
                    .labelStyle(.iconOnly).buttonStyle(.plain).help("Server settings")
                Button(action: sab.chooseFile) {
                    Label("Add NZB", systemImage: "plus").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 13).frame(height: 32)
                        .foregroundStyle(.white).background(Color.ocean.gradient, in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain).disabled(sab.busy)
            }
        }.padding(.horizontal, 24).frame(height: 74).background(WindowDragGestureArea())
    }

    private func summary(_ queue: SABQueue) -> some View {
        HStack(spacing: 18) {
            Label(queue.paused ? "Paused" : queue.status ?? "Queue",
                  systemImage: queue.paused ? "pause.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(queue.paused ? Color.orange : .blue).fontWeight(.semibold)
            Text("\(queue.slots.count) \(queue.slots.count == 1 ? "job" : "jobs")")
            if let size = queue.sizeleft { Text("\(size) left") }
            if let speed = queue.speed, !queue.paused { Text("\(speed)/s") }
            Spacer()
            Button(queue.paused ? "Resume Queue" : "Pause Queue") {
                sab.run(queue.paused ? .resumeQueue : .pauseQueue)
            }.disabled(sab.busy || sab.problem != nil)
        }.lineLimit(1).monospacedDigit().foregroundStyle(.secondary)
            .padding(.horizontal, 24).frame(height: 48).background(.primary.opacity(0.025))
    }

    @ViewBuilder private func jobs(_ queue: SABQueue) -> some View {
        let matches = queue.slots.filter {
            search.isEmpty || $0.filename.localizedCaseInsensitiveContains(search) ||
                $0.cat?.localizedCaseInsensitiveContains(search) == true
        }
        if queue.slots.isEmpty {
            ContentUnavailableView("Queue empty", systemImage: "tray", description: Text("Drop an .nzb file here or choose Add NZB."))
        } else if matches.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { job in
                        row(job)
                        Divider()
                    }
                }.padding(.horizontal, 24).disabled(sab.busy || sab.problem != nil)
            }
        }
    }

    private func row(_ job: SABJob) -> some View {
        let color: Color = job.paused ? .orange : job.status == "Downloading" ? .blue : .secondary
        return HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(job.filename).font(.system(size: 14, weight: .semibold)).truncationMode(.middle).help(job.filename)
                Text([job.cat, job.size, job.priority.map { $0 + " priority" }].compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 7) {
                HStack {
                    Text(job.status).foregroundStyle(color)
                    Spacer()
                    Text(job.progress, format: .percent.precision(.fractionLength(0))).foregroundStyle(.secondary)
                }.font(.callout)
                Meter(fraction: job.progress, color: color)
            }.frame(width: 155)
            Text(job.timeleft == "0:00:00" || job.paused ? "—" : job.timeleft ?? "—")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
            Button(job.paused ? "Resume" : "Pause", systemImage: job.paused ? "play.fill" : "pause.fill") {
                sab.run(job.paused ? .resume(job) : .pause(job))
            }.labelStyle(.iconOnly).buttonStyle(.plain).help(job.paused ? "Resume job" : "Pause job")
            Menu {
                Button("Move to Top") { sab.run(.first(job)) }
                Menu("Priority") {
                    ForEach(SABClient.Priority.allCases, id: \.self) { level in
                        Button(String(describing: level).capitalized) { sab.run(.priority(job, level)) }
                    }
                }
                Divider()
                Button("Remove Job…", role: .destructive) { removal = job }
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Job actions")
        }.lineLimit(1).frame(height: 72)
    }
}
