import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

struct FolderReview: View {
    let model: ClientModel
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var title = ""
    @State private var kind = LibraryKind.tv
    @State private var plan: MediaPlan?
    @State private var busy = false
    @State private var recycle = false
    @State private var confirm = false
    @State private var issue: String?
    @State private var work: Task<Void, Never>?

    private var destination: String { kind == .tv ? model.shows : model.movies }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Organize a folder").font(.title2.bold())
            Text("Choose one movie or series. Episode names and season folders determine where each file belongs.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            Group {
                HStack {
                    Button("Choose Folder…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url {
                            folder = url
                            title = url.lastPathComponent
                            plan = nil
                            issue = nil
                        }
                    }
                    Text(folder?.path ?? "No folder selected").lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Picker("Type", selection: $kind) {
                        Text("TV show").tag(LibraryKind.tv)
                        Text("Movie").tag(LibraryKind.movie)
                    }.labelsHidden().frame(width: 110)
                    TextField("Library folder name", text: $title)
                    Button("Preview", action: preview).disabled(folder == nil || title.isEmpty || destination.isEmpty)
                }
            }.disabled(busy)
            if destination.isEmpty { Text("Set a destination in Folders first.").foregroundStyle(.orange) }
            if let plan {
                Text("\(plan.entries.count) files → \(plan.destination.path)")
                    .font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(plan.entries.indices, id: \.self) { index in
                            let entry = plan.entries[index]
                            Label(String(entry.output.path.dropFirst(plan.destination.path.count + 1)), systemImage: "doc")
                                .lineLimit(1).truncationMode(.middle).help(entry.input.path)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 155).padding(10).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                let protected = model.protects(plan)
                Toggle("Trash newly copied originals after verification", isOn: $recycle)
                    .disabled(busy || protected)
                if protected { Text("A torrent uses this location. Originals will stay in place.").font(.caption) }
            }
            if let issue { Text(issue).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(busy ? "Stop" : "Cancel") {
                    if busy { work?.cancel() } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                if let plan {
                    Button("Organize") {
                        if recycle && !model.protects(plan) { confirm = true }
                        else { apply(plan, trash: false) }
                    }.buttonStyle(.borderedProminent).disabled(busy)
                }
            }
        }
        .frame(width: 500).padding(24)
        .onChange(of: title) { plan = nil }
        .onChange(of: kind) { plan = nil }
        .onDisappear { work?.cancel() }
        .confirmationDialog("Move verified originals to the Trash?", isPresented: $confirm) {
            Button("Copy and Trash Originals", role: .destructive) {
                if let plan { apply(plan, trash: true) }
            }
        } message: { Text("Files already present in the library and unrelated files are left alone.") }
    }

    private func preview() {
        guard let folder else { return }
        issue = nil
        busy = true
        recycle = false
        work = Task {
            defer { busy = false }
            do {
                plan = try await MediaPlan.review(folder: folder, title: title, kind: kind,
                                                  root: URL(fileURLWithPath: destination))
            } catch { issue = error.localizedDescription }
        }
    }

    private func apply(_ plan: MediaPlan, trash: Bool) {
        busy = true
        issue = nil
        work = Task {
            defer { busy = false }
            do {
                try await model.organizeFolder(plan, trash: trash)
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
