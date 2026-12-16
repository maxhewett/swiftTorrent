import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

func bytes(_ value: Int64) -> String {
    value == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}
func rate(_ value: Int64) -> String { bytes(value) + "/s" }

struct SourceMark: View {
    private let torrent: Bool
    private let usenet: Bool

    init(_ transfer: Transfer) {
        torrent = transfer.job == nil
        usenet = !torrent
    }

    init(_ series: Series) {
        torrent = series.hasTorrents
        usenet = series.hasUsenet
    }

    var body: some View {
        let label = torrent && usenet ? "Torrent and Usenet" : usenet ? "Usenet · SABnzbd" : "Torrent · Transmission"
        HStack(spacing: 3) {
            if torrent { Image(systemName: "arrow.triangle.branch") }
            if usenet { Image(systemName: "cloud.fill") }
            Text(torrent && usenet ? "Mixed" : usenet ? "Usenet" : "Torrent")
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(torrent && usenet ? Color.supporting : usenet ? .sea : .oceanInk)
        .fixedSize().help(label)
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
    }
}

extension Transfer {
    var tint: Color {
        if error != 0 { return .orange }
        switch status {
        case 4: return .oceanInk
        case 6: return .sea
        case 1, 2: return .purple
        default: return .supporting
        }
    }

    var remaining: String {
        if let job, status != 0, let value = job.timeleft, value != "0:00:00" { return value }
        guard let eta, eta >= 0, status == 4 else { return "—" }
        if eta < 60 { return "\(eta)s" }
        if eta < 3600 { return "\(eta / 60)m \(eta % 60)s" }
        if eta < 86400 { return "\(eta / 3600)h \(eta / 60 % 60)m" }
        return "\(eta / 86400)d \(eta / 3600 % 24)h"
    }
}

struct Columns: Equatable {
    let width: CGFloat
    var progress: CGFloat { min(212, max(138, width * 0.23)) }
    var hasTime: Bool { width >= 755 }
    var hasRates: Bool { width >= 530 }
    var inset: CGFloat { width < 600 ? 12 : 20 }
    var gap: CGFloat { width < 600 ? 10 : 20 }

    @MainActor func header(order: Binding<Item.Order>) -> some View {
        func heading(_ title: String, _ value: Item.Order) -> some View {
            Button { order.wrappedValue = value } label: {
                HStack(spacing: 4) {
                    Text(title)
                    if order.wrappedValue == value {
                        Image(systemName: value == .title ? "chevron.up" : "chevron.down").font(.system(size: 9))
                    }
                }
            }.buttonStyle(.plain)
        }
        return HStack(spacing: gap) {
            heading("Name", .title).frame(maxWidth: .infinity, alignment: .leading)
            heading("Progress", .progress).frame(width: progress, alignment: .leading)
            if hasRates { heading("Speed", .speed).frame(width: 95, alignment: .trailing) }
            if hasTime { Text("Time left").frame(width: 68, alignment: .trailing) }
            Color.clear.frame(width: 28)
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.supporting)
        .padding(.horizontal, inset).frame(height: 34)
        .background(.primary.opacity(0.024))
    }
}

struct TransferProgress: View {
    let transfer: Transfer
    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 4) {
                Text(transfer.error == 0 ? transfer.state : "Attention").help(transfer.state)
                    .fontWeight(.medium).foregroundStyle(transfer.tint)
                Spacer(minLength: 0)
                Text(transfer.percentDone, format: .percent.precision(.fractionLength(0...1)))
                    .monospacedDigit().foregroundStyle(Color.supporting)
            }.font(.system(size: 12)).lineLimit(1)
            ProgressTrack(transfer: transfer)
        }
    }
}

struct QueueRow: View, Equatable {
    let item: Item
    let columns: Columns
    let selected: Bool
    let model: ClientModel

    nonisolated static func == (lhs: QueueRow, rhs: QueueRow) -> Bool {
        lhs.item == rhs.item && lhs.columns == rhs.columns && lhs.selected == rhs.selected
    }

    var body: some View {
        let t = item.transfer
        HStack(spacing: columns.gap) {
            HStack(spacing: 12) {
                Poster(item: item, width: 36, artwork: model.artwork)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        if t.bandwidthPriority > 0 {
                            Image(systemName: "bolt.fill").font(.caption).foregroundStyle(.orange).help("Boosted")
                        }
                        Text(item.title).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.primary).help(t.name)
                    }
                    HStack(spacing: 5) {
                        SourceMark(t)
                        if !item.detail.isEmpty && columns.width >= 570 {
                            Text(item.detail).truncationMode(.tail)
                            Text("·")
                        }
                        Text(t.sizeWhenDone > 0 ? bytes(t.sizeWhenDone) : t.job?.size ?? "Unknown size").layoutPriority(1)
                    }.font(.system(size: 12)).foregroundStyle(Color.supporting)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            TransferProgress(transfer: t).frame(width: columns.progress)
            if columns.hasRates {
                VStack(alignment: .trailing, spacing: 5) {
                    if t.rateDownload > 0 { speed(t.rateDownload, symbol: "arrow.down", color: .oceanInk) }
                    if t.rateUpload > 0 { speed(t.rateUpload, symbol: "arrow.up", color: .sea) }
                    if t.rateDownload == 0 && t.rateUpload == 0 { Text("—").foregroundStyle(Color.supporting) }
                }.frame(width: 95, alignment: .trailing)
            }
            if columns.hasTime {
                Text(t.remaining).font(.callout.monospacedDigit()).foregroundStyle(Color.supporting)
                    .frame(width: 68, alignment: .trailing)
            }
            PlaybackButton(item: item, model: model)
        }
        .padding(.horizontal, columns.inset).frame(height: 76)
        .modifier(RowSurface(selected: selected))
    }

    private func speed(_ value: Int64, symbol: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(color).fontWeight(.bold)
            Text(rate(value)).foregroundStyle(Color.primary)
        }.font(.callout.monospacedDigit()).lineLimit(1)
    }
}

struct ProgressTrack: View {
    let transfer: Transfer
    var onArtwork = false
    @MotionPreference private var reduceMotion
    var body: some View {
        Meter(fraction: transfer.percentDone, color: transfer.tint, onArtwork: onArtwork)
            .animation(reduceMotion ? nil : .settle, value: transfer.status)
    }
}

struct Meter: View {
    let fraction: Double
    let color: Color
    var onArtwork = false

    var body: some View {
        let progress = min(1, max(0, fraction))
        // Animate a change of state, never every progress sample. Scaling the fill
        // avoids relaying out the surrounding list or gallery on animation frames.
        Capsule().fill(onArtwork ? Color.white.opacity(0.28) : Color.primary.opacity(0.09))
            .frame(height: onArtwork ? 3 : 5)
            .overlay {
                Capsule().fill((onArtwork ? Color.white : color).gradient)
                    .scaleEffect(x: progress, anchor: .leading)
            }
    }
}

struct PlaybackButton: View {
    let item: Item
    let model: ClientModel
    var onArtwork = false
    @MotionPreference private var reduceMotion
    @State private var hovered = false

    var body: some View {
        let paused = item.transfer.individuallyPaused
        let side: CGFloat = 28
        let choose = item.transfer.needsFileChoice
        Button {
            model.command(paused ? .start : .stop, item: item)
        } label: {
            Image(systemName: choose ? "folder" : paused ? "play.fill" : "pause.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(onArtwork || hovered ? Color.white : .supporting)
                .frame(width: side, height: side)
                .background(hovered ? Color.actionFill : onArtwork ? .black.opacity(0.56) : .primary.opacity(0.06), in: Circle())
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .animation(reduceMotion ? nil : .settle, value: paused)
                .scaleEffect(hovered && !reduceMotion ? 1.08 : 1)
                .animation(reduceMotion ? nil : .settle, value: hovered)
        }.buttonStyle(.plain).onHover { hovered = $0 }
        .disabled(!model.canControl(item))
        .help(choose ? "Choose files" : paused ? "Resume" : "Pause")
        .accessibilityLabel(choose ? "Choose files" : paused ? "Resume" : "Pause")
    }
}
