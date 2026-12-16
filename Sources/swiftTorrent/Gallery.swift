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
    var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

// Geometry follows user actions. Background rate changes never animate the entire queue.
extension Animation {
    static let settle = Animation.spring(duration: 0.32, bounce: 0.09)
}

struct ModeSwitch: View {
    @Binding var mode: QueueMode
    @Namespace private var capsule
    @MotionPreference private var reduceMotion

    var body: some View {
        HStack(spacing: 1) {
            ForEach(QueueMode.allCases, id: \.self) { choice in
                Button {
                    mode = choice
                } label: {
                    Image(systemName: choice.symbol).font(.system(size: 13, weight: .semibold))
                        .frame(width: 31, height: 25)
                        .foregroundStyle(mode == choice ? Color.primary : .secondary)
                        .background {
                            if choice == mode {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.13), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "mode", in: capsule)
                            }
                        }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(choice == .list ? "1" : "2")
                .accessibilityLabel(choice.rawValue.capitalized)
                .accessibilityAddTraits(mode == choice ? .isSelected : [])
                .help(choice == .list ? "List  ⌘1" : "Poster gallery  ⌘2")
            }
        }
        .padding(3).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .animation(reduceMotion ? nil : .settle, value: mode)
    }
}

struct PosterGallery: View {
    let entries: [QueueEntry]
    @Binding var expansion: Expansion
    @Bindable var model: ClientModel
    let remove: (Item) -> Void
    @MotionPreference private var reduceMotion
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            let columns = max(2, Int((geo.size.width - 22) / 178))
            let width = max(1, floor((geo.size.width - 48 - CGFloat(columns - 1) * 20) / CGFloat(columns)))
            let fullWidth = width * CGFloat(columns) + CGFloat(columns - 1) * 20
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(0..<((entries.count + columns - 1) / columns), id: \.self) { row in
                            let slice = entries.dropFirst(row * columns).prefix(columns)
                            HStack(alignment: .top, spacing: 20) {
                                ForEach(slice) { entry in
                                    tile(entry, width: width, row: row, scroll: scroll)
                                }
                            }.padding(.top, 16).padding(.bottom, 6).id(row)
                            if let match = slice.first(where: { $0.id == expansion.series }),
                               case .series(let show) = match {
                                episodes(show, width: fullWidth)
                                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }
                    .frame(width: fullWidth, alignment: .leading).frame(maxWidth: .infinity).padding(.bottom, 20)
                }
                .focusable().focused($focused).focusEffectDisabled()
                .onAppear { reveal(columns, scroll: scroll) }
                .onChange(of: columns) { reveal(columns, scroll: scroll) }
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
                    switch entries[index] {
                    case .transfer(let item): model.selected = item.id
                    case .series(let series):
                        model.selected = nil
                        expansion.series = series.id
                    }
                    withAnimation(reduceMotion ? nil : .settle) { scroll.scrollTo(index / columns, anchor: .top) }
                }
                .onDeleteCommand { if let item = model.current { remove(item) } }
            }
        }
    }

    private var indexOfSelection: Int? {
        if let selected = model.selected, let index = entries.firstIndex(where: { $0.id == selected }) { return index }
        return entries.firstIndex { $0.id == expansion.series }
    }

    private func reveal(_ columns: Int, scroll: ScrollViewProxy) {
        if let item = model.current, expansion.series != nil, !entries.contains(where: { $0.id == item.id }) {
            scroll.scrollTo(item.id)
        } else if let index = indexOfSelection {
            scroll.scrollTo(index / columns, anchor: .top)
        }
    }

    @ViewBuilder private func tile(_ entry: QueueEntry, width: CGFloat, row: Int, scroll: ScrollViewProxy) -> some View {
        switch entry {
        case .transfer(let item):
            GalleryTile(item: item, width: width, model: model, selected: model.selected == item.id)
                .equatable()
                .onTapGesture {
                    focused = true
                    model.selected = item.id
                }
                .contextMenu { TransferMenu(item: item, model: model, remove: remove) }
        case .series(let show):
            SeriesHeader(series: show, model: model, expanded: expansion.series == show.id,
                         width: width, gallery: true) {
                focused = true
                withAnimation(reduceMotion ? nil : .settle) {
                    expansion.toggle(show.id, model: model)
                    if expansion.series != nil { scroll.scrollTo(row, anchor: .top) }
                }
            }
        }
    }

    private func episodes(_ show: Series, width: CGFloat) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(show.seasons) { season in
                SeasonHeader(season: season, expansion: $expansion, model: model)
                if !expansion.collapsed.contains(season.id) {
                    ForEach(season.items) { item in
                        EpisodeRow(item: item, model: model, width: width, remove: remove)
                            .id(item.id).onTapGesture { model.selected = item.id }
                        Divider()
                    }
                }
            }
        }
        .frame(width: width)
        .background(Color.ocean.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.09)))
    }
}

private struct GalleryTile: View, Equatable {
    let item: Item
    let width: CGFloat
    let model: ClientModel
    let selected: Bool
    @MotionPreference private var reduceMotion
    @State private var hovered = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.width == rhs.width && lhs.selected == rhs.selected
    }

    var body: some View {
        let transfer = item.transfer
        VStack(alignment: .leading, spacing: 10) {
            Poster(item: item, width: width, artwork: model.artwork)
                .overlay(alignment: .bottom) {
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
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.83)], startPoint: .top, endPoint: .bottom))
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
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 14).stroke(Color.ocean, lineWidth: 3).padding(-4)
                    }
                }
                .shadow(color: .black.opacity(hovered ? 0.24 : 0.13), radius: hovered ? 8 : 3, y: hovered ? 5 : 2)
                .offset(y: hovered && !reduceMotion ? -3 : 0)
                .animation(reduceMotion ? nil : .settle, value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected ? Color.blue : .primary).help(transfer.name)
                    Spacer(minLength: 0)
                    SourceMark(transfer)
                }
                HStack(spacing: 5) {
                    Text(item.detail.isEmpty ? item.kind.title : item.detail)
                    Spacer(minLength: 0)
                    if transfer.rateDownload > 0 {
                        Text(rate(transfer.rateDownload)).foregroundStyle(.blue)
                    } else if transfer.rateUpload > 0 {
                        Text("↑ " + rate(transfer.rateUpload)).foregroundStyle(Color.sea)
                    } else { Text(transfer.job?.size ?? bytes(transfer.sizeWhenDone)) }
                }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }.lineLimit(1)
        }
        .frame(width: width).contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.selected = item.id }
    }
}

struct TransferMenu: View {
    let item: Item
    let model: ClientModel
    let remove: (Item) -> Void

    var body: some View {
        let paused = item.transfer.individuallyPaused
        Button(paused ? "Resume" : "Pause") {
            model.command(paused ? .start : .stop, item: item)
        }.disabled(!model.canControl(item))
        if let job = item.transfer.job {
            SABJobActions(sab: model.sab, job: job).disabled(!model.canControl(item))
            if let base = model.sab.base { Link("Open SABnzbd", destination: base) }
        } else {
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
