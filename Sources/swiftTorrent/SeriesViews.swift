import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

struct Expansion {
    var series: String?
    var collapsed = Set<String>()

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

struct SeriesHeader: View {
    let series: Series
    let model: ClientModel
    let expanded: Bool
    let width: CGFloat
    let gallery: Bool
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
                            .offset(y: expanded ? 0 : CGFloat(-4 * layer))
                    }
                }
                .overlay {
                    if expanded { RoundedRectangle(cornerRadius: 14).stroke(Color.ocean, lineWidth: 3).padding(-4) }
                }
                .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                .offset(y: hover && !reduceMotion ? -3 : 0)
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
                if gallery { SourceMark(series) }
            }
            HStack(spacing: 5) {
                if !gallery { SourceMark(series) }
                Text(!gallery && width < 520 ? "\(series.count) transfers" : series.subtitle)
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
                Text(season.title).font(.headline)
                Text("\(season.items.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.supporting)
                    .padding(.horizontal, 6).frame(height: 16).background(.primary.opacity(0.06), in: Capsule())
                Spacer()
            }.padding(.horizontal, 16).frame(height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain).background(.primary.opacity(0.035))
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
            HStack(spacing: 12) {
                SourceMark(t)
                Text(item.episodeLabel ?? "Pack").font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.supporting).lineLimit(1).frame(minWidth: 58, alignment: .leading)
                if width >= 450 { Text(item.episodeTitle).lineLimit(1).truncationMode(.tail).help(t.name) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            TransferProgress(transfer: t).frame(width: layout.progress)
            if layout.hasRates {
                Text(t.rateDownload > 0 ? rate(t.rateDownload) : t.rateUpload > 0 ? "↑ " + rate(t.rateUpload) : "—")
                    .font(.callout.monospacedDigit()).lineLimit(1).frame(width: 95, alignment: .trailing)
            }
            if layout.hasTime {
                Text(t.remaining).font(.callout).foregroundStyle(Color.supporting).frame(width: 68, alignment: .trailing)
            }
            PlaybackButton(item: item, model: model)
        }.padding(.horizontal, layout.inset).frame(height: 49)
        .contentShape(Rectangle())
        .modifier(RowSurface(selected: model.selected == item.id))
        .contextMenu { TransferMenu(item: item, model: model, remove: remove) }
    }
}
