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
    @AppStorage("showTransferTypes") private var showTypes = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            content(height: proxy.size.height)
        }
        .frame(width: 198)
        .background(scheme == .dark ? Color(white: 0.115) : Color(red: 0.949, green: 0.96, blue: 0.979))
    }

    private func content(height: CGFloat) -> some View {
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
                    ForEach(QueueActivity.allCases, id: \.self) { entry in link(entry) }
                    categories.padding(.top, height > 580 ? 12 : 3)
                    section("Server queue").padding(.top, height > 580 ? 18 : 6)
                    sabLink
                }.padding(.horizontal, 10).padding(.vertical, height > 580 ? 16 : 5)
            }
            if !model.showingSAB && (height >= 640 || !showTypes) {
                Throughput(samples: model.samples, showGraph: height >= 700 || !showTypes)
            }
            Divider().padding(.horizontal, 16)
            HStack(spacing: 7) {
                Circle().fill(model.online ? Color.sea : .orange).frame(width: 7, height: 7)
                Text(model.online ? model.connection : "Connecting…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                SettingsLink { Image(systemName: "gearshape").font(.title3) }.buttonStyle(.plain).help("Settings")
            }.padding(.horizontal, 17).frame(height: 48)
        }
    }

    private func section(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1)
            .foregroundStyle(.secondary).padding(.leading, 11).padding(.bottom, 6)
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(reduceMotion ? nil : .settle) { showTypes.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(showTypes ? "Filter by type" : filter.category?.title ?? "Filter by type")
                            .font(.callout.weight(.semibold))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(showTypes ? 90 : 0))
                        Spacer()
                    }.foregroundStyle(.secondary).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if filter.category != nil {
                    Button("Clear") { filter.category = nil }
                        .font(.caption).buttonStyle(.link).help("Show all types")
                }
            }.padding(.horizontal, 11).frame(height: 26)
            if showTypes {
                ForEach(LibraryKind.allCases, id: \.self) { kind in
                    let selected = filter.category == kind
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            model.showingSAB = false
                            filter.category = selected ? nil : kind
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: kind.symbol).frame(width: 19)
                                .foregroundStyle(selected ? Color.blue : .secondary)
                            Text(kind.title).fontWeight(selected ? .medium : .regular)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark").font(.caption.bold())
                            } else {
                                Text("\(model.items.count { $0.kind == kind && filter.activity.matches($0) })")
                                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(selected ? Color.blue : .primary)
                        .padding(.horizontal, 11).frame(height: 30)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var sabLink: some View {
        Button { model.showingSAB = true } label: {
            HStack(spacing: 9) {
                Image(systemName: "arrow.down.square.fill").font(.system(size: 16)).foregroundStyle(.orange).frame(width: 19)
                Text("SABnzbd").fontWeight(model.showingSAB ? .semibold : .regular)
                Spacer()
                if let problem = model.sab.problem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem)
                } else if let queue = model.sab.snapshot {
                    Text("\(queue.slots.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 11).frame(height: 34)
            .background(Color.orange.opacity(model.showingSAB ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(model.showingSAB ? .isSelected : [])
    }

    @ViewBuilder private func link(_ entry: QueueActivity) -> some View {
        let selected = !model.showingSAB && filter.activity == entry
        let count = model.items.count { filter.matchesCategory($0) && entry.matches($0) }
        if entry != .errors || count > 0 || selected {
            Button {
                model.showingSAB = false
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
    let showGraph: Bool
    var body: some View {
        let current = samples.last ?? Bandwidth()
        VStack(spacing: 8) {
            if showGraph && samples.contains(where: { $0 != Bandwidth() }) {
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
