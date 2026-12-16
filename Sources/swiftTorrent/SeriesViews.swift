import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

struct Expansion {
    var series: String?
    var collapsed = Set<String>()

    mutating func sync(selection: String?, entries: [QueueEntry]) {
        guard let selection else {
            if !entries.contains(where: { $0.id == series }) { series = nil }
            return
        }
        for case .series(let show) in entries {
            if let season = show.seasons.first(where: { $0.items.contains { $0.id == selection } }) {
                series = show.id
                collapsed.remove(season.id)
                return
            }
        }
        series = nil
    }

    @MainActor mutating func toggle(_ id: String, model: ClientModel) {
        series = series == id ? nil : id
        model.selected = nil
    }

    @MainActor mutating func toggleSeason(_ season: Series.Season, model: ClientModel) {
        if collapsed.remove(season.id) == nil {
            collapsed.insert(season.id)
            if season.items.contains(where: { $0.id == model.selected }) { model.selected = nil }
        }
    }
}

extension Series {
    var subtitle: String {
        let seasonsText = seasons.count == 1 ? seasons[0].title : "\(seasons.count) seasons"
        return "\(seasonsText) · \(count) transfers"
    }
}

struct PosterFlight: ViewModifier {
    let id: String
    let flight: Namespace.ID?
    @MotionPreference private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if let flight, !reduceMotion {
            content.matchedGeometryEffect(id: id, in: flight)
        } else { content }
    }
}

struct SeriesHeader: View {
    let series: Series
    let model: ClientModel
    let expanded: Bool
    let width: CGFloat
    let gallery: Bool
    var flight: Namespace.ID? = nil
    let toggle: () -> Void
    @MotionPreference private var reduceMotion
    @State private var hover = false

    var body: some View {
        Button(action: toggle) {
            if gallery { tile } else { row }
        }.buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(expanded ? "Collapse series" : "Show seasons and transfers")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .foregroundStyle(expanded || hover ? Color.oceanInk : .supporting)
            .frame(width: 18, height: 18)
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 10) {
            Poster(item: series.cover, width: width, artwork: model.artwork)
                .overlay(alignment: .topLeading) {
                    Label("\(series.count)", systemImage: "square.stack.3d.up.fill")
                        .font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(.black.opacity(0.62), in: Capsule()).padding(9)
                }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 7) {
                        HStack {
                            Text(series.needsAttention ? "Attention" : series.download > 0 ? rate(series.download) : "Series")
                            Spacer()
                            Text(series.progress, format: .percent.precision(.fractionLength(0)))
                        }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        Meter(fraction: series.progress, color: .white, onArtwork: true)
                    }
                    .padding(11).padding(.top, 24)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.83)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .background {
                    ForEach(1...2, id: \.self) { layer in
                        RoundedRectangle(cornerRadius: 10).fill(.secondary.opacity(0.28))
                            .padding(.horizontal, CGFloat(6 * layer))
                            .rotationEffect(.degrees(hover && !reduceMotion ? (layer == 1 ? -4 : 5) : 0), anchor: .bottom)
                            .offset(y: CGFloat(-4 * layer))
                    }
                }
                .overlay {
                    if expanded { RoundedRectangle(cornerRadius: 14).stroke(Color.ocean, lineWidth: 3).padding(-4) }
                }
                .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                .offset(y: hover && !reduceMotion ? -4 : 0)
                .modifier(PosterFlight(id: series.id, flight: flight))
                .animation(reduceMotion ? nil : .settle, value: hover)
            HStack(spacing: 2) {
                name
                Spacer(minLength: 0)
                chevron
            }
        }.frame(width: width).contentShape(Rectangle())
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(series.cover.title).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(expanded ? Color.oceanInk : .primary)
            }
            HStack(spacing: 5) {
                SourceMark(series)
                Text(gallery || width < 600 ? "\(series.seasons.count) \(series.seasons.count == 1 ? "season" : "seasons")" : series.subtitle)
                    .font(.caption).foregroundStyle(Color.supporting).help(series.subtitle)
            }
        }.lineLimit(1)
    }

    private var row: some View {
        let layout = Columns(width: width)
        return HStack(spacing: layout.gap) {
            HStack(spacing: 12) {
                Poster(item: series.cover, width: 36, artwork: model.artwork)
                name
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 7) {
                HStack {
                    Text(series.needsAttention ? "Attention" : "Series").foregroundStyle(series.needsAttention ? Color.orange : .supporting)
                    Spacer()
                    Text(series.progress, format: .percent.precision(.fractionLength(0...1)))
                }.font(.callout)
                Meter(fraction: series.progress, color: .oceanInk)
            }.frame(width: layout.progress)
            if layout.hasRates {
                Text(series.download > 0 ? rate(series.download) : series.upload > 0 ? "↑ " + rate(series.upload) : "—")
                    .font(.callout).frame(width: 95, alignment: .trailing)
            }
            if layout.hasTime { Color.clear.frame(width: 68) }
            chevron.frame(width: 28)
        }
        .padding(.horizontal, layout.inset).frame(height: 76)
        .background(.primary.opacity(hover ? 0.05 : 0))
        .contentShape(Rectangle())
    }
}

struct SeasonHeader: View {
    let season: Series.Season
    @Binding var expansion: Expansion
    let model: ClientModel
    @MotionPreference private var reduceMotion

    var body: some View {
        let closed = expansion.collapsed.contains(season.id)
        Button {
            withAnimation(reduceMotion ? nil : .settle) { expansion.toggleSeason(season, model: model) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(closed ? 0 : 90)).foregroundStyle(Color.supporting)
                Text(season.title).font(.callout.bold())
                Text("\(season.items.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.supporting)
                Rectangle().fill(.primary.opacity(0.10)).frame(height: 1)
            }.padding(.leading, 30).padding(.trailing, 18).frame(height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityValue(closed ? "Collapsed" : "Expanded")
    }
}

struct EpisodeRow: View {
    let item: Item
    let model: ClientModel
    let width: CGFloat
    let remove: (Item) -> Void

    var body: some View {
        let t = item.transfer
        let layout = Columns(width: width)
        HStack(spacing: layout.gap) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.episodes.isEmpty ? (item.packSeasons.count > 1 ? item.episodeLabel ?? "Season pack" : "Season pack") : item.episodeTitle)
                    .font(.callout.weight(.medium)).lineLimit(1).help(t.name)
                HStack(spacing: 7) {
                    if let marker = item.episodeLabel, !item.episodes.isEmpty {
                        Text(marker).font(.caption.monospacedDigit()).foregroundStyle(Color.supporting).lineLimit(1)
                    }
                    SourceMark(t)
                }
            }.padding(.leading, width < 500 ? 21 : 38).frame(maxWidth: .infinity, alignment: .leading)
            TransferProgress(transfer: t).frame(width: layout.progress)
            if layout.hasRates {
                Text(t.rateDownload > 0 ? rate(t.rateDownload) : t.rateUpload > 0 ? "↑ " + rate(t.rateUpload) : "—")
                    .font(.callout.monospacedDigit()).lineLimit(1).frame(width: 95, alignment: .trailing)
            }
            if layout.hasTime {
                Text(t.remaining).font(.callout).foregroundStyle(Color.supporting).frame(width: 68, alignment: .trailing)
            }
            PlaybackButton(item: item, model: model)
        }.padding(.horizontal, layout.inset).frame(height: 52)
        .contentShape(Rectangle())
        .modifier(RowSurface(selected: model.selected == item.id))
        .contextMenu { TransferMenu(item: item, model: model, remove: remove) }
    }
}

struct EpisodeList: View {
    let show: Series
    @Binding var expansion: Expansion
    let model: ClientModel
    let width: CGFloat
    let select: (Item) -> Void
    let remove: (Item) -> Void
    @MotionPreference private var reduceMotion

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(show.seasons) { season in
                SeasonHeader(season: season, expansion: $expansion, model: model)
                if !expansion.collapsed.contains(season.id) {
                    ForEach(season.items) { item in
                        let position = season.items.prefix(5).firstIndex { $0.id == item.id } ?? 5
                        EpisodeRow(item: item, model: model, width: width, remove: remove)
                            .id("episode:" + item.id)
                            .onTapGesture { select(item) }
                            .accessibilityAction { select(item) }
                            .transition(reduceMotion ? .identity : .asymmetric(
                                insertion: .opacity.combined(with: .offset(x: -16, y: -5))
                                    .animation(.spring(duration: 0.39, bounce: 0.15).delay(Double(position) * 0.027)),
                                removal: .opacity.animation(.easeOut(duration: 0.12))))
                    }
                }
            }
        }
        .padding(.bottom, 10)
        .background(Color.ocean.opacity(0.038))
        .overlay(alignment: .leading) {
            Capsule().fill(Color.ocean.opacity(0.28)).frame(width: 2)
                .padding(.leading, 17).padding(.bottom, 12).allowsHitTesting(false)
        }
    }
}
