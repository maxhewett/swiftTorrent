import SwiftUI
import TorrentKit

extension Color {
    static let ocean = Color(red: 0.12, green: 0.43, blue: 0.94)
    static let sea = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.23, green: 0.83, blue: 0.65, alpha: 1)
            : NSColor(red: 0, green: 0.53, blue: 0.38, alpha: 1)
    })
    static let panel = Color(nsColor: .windowBackgroundColor)
}

enum QueueFilter: String, CaseIterable {
    case all = "All Transfers", downloading = "Downloading", queued = "Queued", seeding = "Seeding"
    case paused = "Paused", errors = "Needs Attention"
    case movies = "Movies", shows = "TV Shows", other = "Other"

    var icon: String {
        switch self {
        case .all: "tray.2"
        case .downloading: "arrow.down.circle"
        case .queued: "clock"
        case .seeding: "arrow.up.circle"
        case .paused: "pause.circle"
        case .errors: "exclamationmark.triangle"
        case .movies: "film"
        case .shows: "tv"
        case .other: "folder"
        }
    }

    func matches(_ item: Item) -> Bool {
        switch self {
        case .all: true
        case .downloading: item.transfer.status == 4
        case .queued: [1, 3, 5].contains(item.transfer.status)
        case .seeding: item.transfer.status == 6
        case .paused: item.transfer.status == 0
        case .errors: item.transfer.error != 0
        case .movies: item.kind == .movie
        case .shows: item.kind == .tv
        case .other: item.kind == .other
        }
    }
}

struct Bandwidth: Equatable {
    var down: Int64 = 0
    var up: Int64 = 0
}

struct Sidebar: View {
    let model: ClientModel
    @Binding var filter: QueueFilter
    @MotionPreference private var reduceMotion
    @Environment(\.openSettings) private var openSettings
    @Namespace private var highlight
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "swift").font(.system(size: 22)).foregroundStyle(Color.ocean.gradient)
                Text("swiftTorrent").font(.system(size: 18, weight: .bold, design: .rounded))
                Spacer()
            }.padding(.leading, 20).padding(.top, 32).frame(height: 74)
                .background(WindowDragGestureArea())
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    section("Activity")
                    ForEach([QueueFilter.all, .downloading, .queued, .seeding, .paused, .errors], id: \.self) { entry in
                        link(entry)
                    }
                    section("Library").padding(.top, 13)
                    ForEach([QueueFilter.movies, .shows, .other], id: \.self) { entry in link(entry) }
                }.padding(.horizontal, 10).padding(.vertical, 12)
            }
            Spacer(minLength: 8)
            if model.artwork.connections.isEmpty && !model.artwork.isolated {
                Button {
                    model.preferences = .artwork
                    openSettings()
                } label: {
                    HStack {
                        Image(systemName: "photo.stack")
                        Text("Connect posters").font(.callout.weight(.medium))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.foregroundStyle(.blue).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 18).padding(.top, 6)
            }
            Throughput(samples: model.samples)
            Divider().padding(.horizontal, 16)
            HStack(spacing: 7) {
                Circle().fill(model.online ? Color.sea : .orange).frame(width: 7, height: 7)
                Text(model.online ? model.connection : "Connecting…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                SettingsLink { Image(systemName: "gearshape").font(.title3) }.buttonStyle(.plain).help("Settings")
            }.padding(.horizontal, 17).frame(height: 48)
        }
        .frame(width: 198)
        .background(scheme == .dark ? Color(white: 0.115) : Color(red: 0.949, green: 0.96, blue: 0.979))
    }

    private func section(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1)
            .foregroundStyle(.secondary).padding(.leading, 11).padding(.bottom, 6)
    }

    @ViewBuilder private func link(_ entry: QueueFilter) -> some View {
        let selected = filter == entry
        let count = model.items.count(where: entry.matches)
        if entry != .errors || count > 0 || selected {
            Button {
                withAnimation(reduceMotion ? nil : .settle) { filter = entry }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: entry.icon).font(.system(size: 15, weight: .medium)).frame(width: 19)
                        .foregroundStyle(entry == .errors ? Color.orange : selected ? .blue : .secondary)
                    Text(entry.rawValue).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                    Spacer(minLength: 3)
                    Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(selected ? Color.blue : .secondary)
                }
                .padding(.horizontal, 11).frame(height: 34)
                .foregroundStyle(selected ? Color.blue : .primary)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 8).fill(Color.ocean.opacity(0.13))
                            .matchedGeometryEffect(id: "filter", in: highlight)
                    }
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

private struct Throughput: View {
    let samples: [Bandwidth]
    var body: some View {
        let current = samples.last ?? Bandwidth()
        VStack(spacing: 8) {
            if samples.contains(where: { $0 != Bandwidth() }) {
                Canvas { context, size in
                    let peak = CGFloat(samples.map { max($0.down, $0.up) }.max() ?? 1)
                    func draw(_ key: KeyPath<Bandwidth, Int64>, color: Color) {
                        var path = Path()
                        let step = size.width / 29
                        let start = CGFloat(30 - samples.count) * step
                        for (index, sample) in samples.enumerated() {
                            let point = CGPoint(x: start + CGFloat(index) * step,
                                y: size.height * (1 - CGFloat(sample[keyPath: key]) / peak))
                            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                        path.addLine(to: CGPoint(x: size.width, y: size.height))
                        path.addLine(to: CGPoint(x: start, y: size.height))
                        context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.25), color.opacity(0.02)]),
                            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    }
                    draw(\.down, color: .ocean)
                    draw(\.up, color: .sea)
                }.frame(height: 40).accessibilityHidden(true)
            }
            speed("Download", current.down, "arrow.down", .blue)
            speed("Upload", current.up, "arrow.up", .sea)
        }.padding(17)
    }

    private func speed(_ title: String, _ value: Int64, _ symbol: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).fontWeight(.bold).foregroundStyle(color)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(rate(value)).fontWeight(.medium)
        }.font(.callout.monospacedDigit()).lineLimit(1)
    }
}
