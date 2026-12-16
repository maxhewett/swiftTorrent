import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

@propertyWrapper
struct MotionPreference: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @AppStorage("reduceMotion") private var local = false
    var wrappedValue: Bool { system || local }
}

enum QueueMode: String, CaseIterable {
    case list, gallery
}

// Geometry follows user actions. Background rate changes never animate the entire queue.
extension Animation {
    static let settle = Animation.spring(duration: 0.32, bounce: 0.09)
}

struct ModeSwitch: View {
    @Binding var mode: QueueMode
    var body: some View {
        ChoiceStrip(selection: $mode, compact: true, options: [
            .init(.list, "List", "list.bullet", shortcut: "1"),
            .init(.gallery, "Gallery", "square.grid.2x2", shortcut: "2")
        ])
    }
}

struct PosterGallery: View {
    let entries: [QueueEntry]
    @Binding var expansion: Expansion
    @Bindable var model: ClientModel
    let select: (Item) -> Void
    let remove: (Item) -> Void
    @MotionPreference private var reduceMotion
    @FocusState private var focused: Bool

    @State private var returnID: String?
    @Namespace private var posterFlight

    private var openShow: Series? {
        guard let id = expansion.series, case .series(let show) = entries.first(where: { $0.id == id }) else { return nil }
        return show
    }

    var body: some View {
        GeometryReader { geo in
            let columns = max(2, Int((geo.size.width - 22) / 178))
            let width = max(1, floor((geo.size.width - 48 - CGFloat(columns - 1) * 20) / CGFloat(columns)))
            if let show = openShow {
                detail(show, width: geo.size.width)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(x: 52)))
            } else {
                grid(columns: columns, width: width)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }.clipped()
    }

    private func grid(columns: Int, width: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 20), count: columns), spacing: 26) {
                    ForEach(entries) { entry in tile(entry, width: width).id(entry.id) }
                }.padding(.vertical, 24)
            }
            .focusable().focused($focused).focusEffectDisabled()
            .onAppear {
                if let key = model.selected ?? returnID { scroll.scrollTo(key, anchor: .center) }
                if returnID != nil { focused = true }
            }
            .onChange(of: columns) {
                if let key = model.selected { scroll.scrollTo(key, anchor: .center) }
            }
            .onMoveCommand { direction in
                let step: Int
                switch direction {
                case .up: step = -columns
                case .down: step = columns
                case .left: step = -1
                case .right: step = 1
                @unknown default: return
                }
                guard !entries.isEmpty else { return }
                let index = min(entries.count - 1, max(0, indexOfSelection.map { $0 + step } ?? 0))
                withAnimation(reduceMotion ? nil : .settle) {
                    switch entries[index] {
                    case .transfer(let item):
                        returnID = nil
                        select(item)
                    case .series(let series):
                        model.selected = nil
                        returnID = series.id
                    }
                    scroll.scrollTo(entries[index].id)
                }
            }
            .onKeyPress(.return) {
                guard let index = indexOfSelection else { return .ignored }
                switch entries[index] {
                case .transfer(let item): select(item)
                case .series(let show): open(show)
                }
                return .handled
            }
            .onDeleteCommand { if let item = model.current { remove(item) } }
        }
    }

    private var indexOfSelection: Int? {
        if let selected = model.selected, let index = entries.firstIndex(where: { $0.id == selected }) { return index }
        return entries.firstIndex { $0.id == returnID }
    }

    @ViewBuilder private func tile(_ entry: QueueEntry, width: CGFloat) -> some View {
        switch entry {
        case .transfer(let item):
            GalleryTile(item: item, width: width, model: model, selected: model.selected == item.id)
                .equatable()
                .onTapGesture {
                    focused = true
                    returnID = nil
                    select(item)
                }
                .accessibilityAction { select(item) }
                .contextMenu { TransferMenu(item: item, model: model, remove: remove) }
        case .series(let show):
            SeriesHeader(series: show, model: model, expanded: expansion.series == show.id,
                         width: width, gallery: true, flight: posterFlight,
                         highlighted: returnID == show.id && model.selected == nil && focused) {
                open(show)
            }
        }
    }

    private func open(_ show: Series) {
        focused = true
        withAnimation(reduceMotion ? nil : .spring(duration: 0.46, bounce: 0.16)) {
            expansion.toggle(show.id, model: model)
        }
    }

    private func detail(_ show: Series, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    returnID = show.id
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.41, bounce: 0.17)) {
                        expansion.toggle(show.id, model: model)
                    }
                } label: {
                    Label("Back to Transfers", systemImage: "chevron.left")
                        .font(.callout.bold()).foregroundStyle(Color.oceanInk)
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Spacer()
                SourceMark(show)
            }.padding(.horizontal, 20).frame(height: 40)
            HStack(spacing: 17) {
                Poster(item: show.cover, width: 66, artwork: model.artwork)
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 4)
                    .modifier(PosterFlight(id: show.id, flight: posterFlight))
                VStack(alignment: .leading, spacing: 6) {
                    Text(show.cover.title).font(.title.bold()).lineLimit(2)
                    Text(show.subtitle).foregroundStyle(Color.supporting)
                    HStack {
                        Meter(fraction: show.progress, color: .oceanInk)
                        Text(show.progress, format: .percent.precision(.fractionLength(0))).font(.caption)
                    }
                }
            }.padding(.horizontal, 20).padding(.bottom, 16).padding(.top, 6)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    EpisodeList(show: show, expansion: $expansion, model: model, width: width, select: {
                        select($0)
                        focused = true
                    }, remove: remove)
                }
                .focusable().focused($focused).focusEffectDisabled()
                .onAppear {
                    focused = true
                    if let id = model.selected { scroll.scrollTo("episode:" + id) }
                }
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down else { return }
                    let items = show.seasons.filter { !expansion.collapsed.contains($0.id) }.flatMap(\.items)
                    guard !items.isEmpty else { return }
                    let next = items.firstIndex { $0.id == model.selected }.map { $0 + (direction == .up ? -1 : 1) } ?? 0
                    let item = items[min(items.count - 1, max(0, next))]
                    select(item)
                    scroll.scrollTo("episode:" + item.id)
                }
                .onDeleteCommand { if let item = model.current { remove(item) } }
            }
        }.background(alignment: .top) {
            LinearGradient(colors: [Color.ocean.opacity(0.095), .clear], startPoint: .top, endPoint: .bottom).frame(height: 200)
        }
    }
}

private struct GalleryTile: View, Equatable {
    let item: Item
    let width: CGFloat
    let model: ClientModel
    let selected: Bool


    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.width == rhs.width && lhs.selected == rhs.selected
    }

    var body: some View {
        let transfer = item.transfer
        VStack(alignment: .leading, spacing: 13) {
            FocusCover(item: item, width: width, model: model) {
                Color.clear.overlay(alignment: .bottom) {
                    VStack(spacing: 7) {
                        HStack(spacing: 5) {
                            Circle().fill(transfer.error != 0 ? Color.orange : transfer.status == 6 ? .mint :
                                transfer.status == 4 ? .cyan : .white.opacity(0.8)).frame(width: 6, height: 6)
                            Text(transfer.error == 0 ? transfer.state : "Attention").lineLimit(1)
                            Spacer(minLength: 0)
                            if !transfer.complete {
                                Text(transfer.percentDone, format: .percent.precision(.fractionLength(0)))
                            }
                        }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        if !transfer.complete {
                            ProgressTrack(transfer: transfer, onArtwork: true)
                        }
                    }
                    .padding(11).padding(.top, 24)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.69), .black.opacity(0.94)],
                                               startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .overlay(alignment: .topTrailing) {
                    PlaybackButton(item: item, model: model, onArtwork: true).padding(9)
                }
                .overlay(alignment: .topLeading) {
                    if transfer.bandwidthPriority > 0 || item.season != nil {
                        HStack(spacing: 4) {
                            if transfer.bandwidthPriority > 0 {
                                Image(systemName: "bolt.fill").foregroundStyle(.yellow).help("Boosted")
                            }
                            if let episode = item.episodeLabel {
                                Text(episode).font(.caption.bold()).lineLimit(1)
                            }
                        }
                        .foregroundStyle(.white).padding(.horizontal, 8).frame(height: 28)
                        .background(.black.opacity(0.6), in: Capsule()).padding(9).padding(.trailing, 34)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.oceanInk)
                    }
                    Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(selected ? Color.oceanInk : .primary).help(transfer.name)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 5) {
                    SourceMark(transfer)
                    Spacer(minLength: 0)
                    if transfer.rateDownload > 0 {
                        Text(rate(transfer.rateDownload)).foregroundStyle(Color.oceanInk)
                    } else if transfer.rateUpload > 0 {
                        Text("↑ " + rate(transfer.rateUpload)).foregroundStyle(Color.sea)
                    } else { Text(transfer.job?.size ?? bytes(transfer.sizeWhenDone)) }
                }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }.lineLimit(1)
        }
        .frame(width: width).contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct TransferMenu: View {
    let item: Item
    let model: ClientModel
    let remove: (Item) -> Void

    var body: some View {
        let paused = item.transfer.individuallyPaused
        Button(item.transfer.needsFileChoice ? "Choose Files…" : paused ? "Resume" : "Pause") {
            model.command(paused ? .start : .stop, item: item)
        }.disabled(!model.canControl(item))
        if let job = item.transfer.job {
            SABJobActions(sab: model.sab, job: job).disabled(!model.canControl(item))
            if let base = model.sab.base { Link("Open SABnzbd", destination: base) }
        } else {
            if !item.transfer.needsFileChoice {
                Button("Choose Files…") {
                    model.selected = item.id
                    model.showingFiles = true
                }
            }
            Button(item.transfer.bandwidthPriority > 0 ? "Normal Priority" : "Boost") {
                model.command(.boost(item.transfer.bandwidthPriority <= 0), item: item)
            }
            Button("Show Download Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: item.transfer.downloadDir)) }
        }
        if let request = PosterRequest(item), model.artwork.connections[request.service] != nil {
            Button("Refresh Poster") {
                Task {
                    if !(await model.artwork.refresh(request)) {
                        model.message = "No poster found in " + request.service.rawValue + ". Check the connection and On Grab match."
                    }
                }
            }
        }
        Divider()
        Button("Remove Transfer…") { remove(item) }.disabled(!model.canControl(item))
    }
}
