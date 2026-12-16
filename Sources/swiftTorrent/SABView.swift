import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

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
                Text("Jobs appear in All Transfers. Use the cloud menu in the toolbar to filter by source or pause the Usenet queue.")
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

struct ServerMenu: View {
    let model: ClientModel
    @Binding var filter: TransferFilter
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let sab = model.sab
        Menu {
            Picker("Source", selection: $filter.source) {
                Text("All Sources").tag(nil as TransferFilter.Source?)
                Label("Torrents", systemImage: "arrow.triangle.branch").tag(TransferFilter.Source.torrent as TransferFilter.Source?)
                Label("Usenet", systemImage: "cloud.fill").tag(TransferFilter.Source.usenet as TransferFilter.Source?)
            }.pickerStyle(.inline)
            Divider()
            if let issue = sab.problem { Text(issue) }
            if let queue = sab.snapshot {
                Text("SABnzbd · \(queue.slots.count) jobs · \(queue.sizeleft ?? "—") left")
                Button(queue.paused ? "Resume Usenet Queue" : "Pause Usenet Queue") {
                    sab.run(queue.paused ? .resumeQueue : .pauseQueue)
                }.disabled(sab.busy || sab.problem != nil)
            }
            if let base = sab.base {
                Button("Refresh SABnzbd") { Task { await sab.refresh() } }.disabled(sab.refreshing || sab.busy)
                Link("Open SABnzbd", destination: base)
            }
            Button("Server Settings…") { model.preferences = .sab; openSettings() }
        } label: {
            Image(systemName: sab.problem != nil ? "exclamationmark.icloud.fill" :
                    sab.snapshot?.paused == true ? "icloud.slash" : "cloud.fill")
                .foregroundStyle(sab.problem != nil || sab.snapshot?.paused == true ? Color.orange :
                                 filter.source != nil ? Color.blue : .secondary)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(sab.problem ?? "Filter sources and manage SABnzbd")
        .accessibilityLabel("Transfer sources and SABnzbd")
    }
}

struct SABJobActions: View {
    let sab: SABModel
    let job: SABJob

    var body: some View {
        Button("Move to Top") { sab.run(.first(job)) }
        Menu("Priority") {
            ForEach(SABClient.Priority.allCases, id: \.self) { level in
                Button(String(describing: level).capitalized) { sab.run(.priority(job, level)) }
            }
        }
    }
}
