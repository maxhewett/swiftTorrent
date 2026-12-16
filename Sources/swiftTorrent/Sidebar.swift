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

extension QueueActivity {
    var icon: String {
        switch self {
        case .all: "tray.2"
        case .downloading: "arrow.down.circle"
        case .queued: "clock"
        case .seeding: "arrow.up.circle"
        case .paused: "pause.circle"
        case .errors: "exclamationmark.triangle"
        }
    }
}

extension LibraryKind {
    var symbol: String {
        switch self {
        case .movie: "film"
        case .tv: "tv"
        case .other: "folder"
        }
    }
}

struct AppMark: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable().interpolation(.high).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct Bandwidth: Equatable {
    var down: Int64 = 0
    var up: Int64 = 0
}

struct Sidebar: View {
    let model: ClientModel
    @Binding var filter: TransferFilter
    @MotionPreference private var reduceMotion
    @Namespace private var highlight
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AppMark(size: 36)
                Text("swiftTorrent").font(.system(size: 18, weight: .bold, design: .rounded))
                Spacer()
            }.padding(.leading, 14).padding(.top, 32).frame(height: 74)
                .background(WindowDragGestureArea())
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    section("Transfers")
                    categoryMenu.padding(.bottom, 9)
                    ForEach(QueueActivity.allCases, id: \.self) { entry in link(entry) }
                }.padding(.horizontal, 10).padding(.vertical, 16)
            }
            Spacer(minLength: 8)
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

    private var categoryMenu: some View {
        Menu {
            Picker("Category", selection: $filter.category) {
                Text("All Categories").tag(nil as LibraryKind?)
                Divider()
                ForEach(LibraryKind.allCases, id: \.self) { kind in
                    Label(kind.title, systemImage: kind.symbol).tag(Optional(kind))
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: filter.category?.symbol ?? "line.3.horizontal.decrease.circle")
                Text(filter.category?.title ?? "All Categories").font(.callout.weight(.medium))
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium))
            }
            .padding(.horizontal, 10).frame(height: 30)
            .foregroundStyle(filter.category == nil ? Color.primary : Color.blue)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.11)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .padding(.horizontal, 5).help("Filter transfers by category")
    }

    @ViewBuilder private func link(_ entry: QueueActivity) -> some View {
        let selected = filter.activity == entry
        let count = model.items.count { filter.matchesCategory($0) && entry.matches($0) }
        if entry != .errors || count > 0 || selected {
            Button {
                withAnimation(reduceMotion ? nil : .settle) { filter.activity = entry }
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
