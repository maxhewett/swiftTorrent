import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

extension Color {
    static let ocean = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.42, green: 0.73, blue: 1, alpha: 1)
            : NSColor(red: 0.09, green: 0.37, blue: 0.82, alpha: 1)
    })
    static let actionFill = Color(red: 0.08, green: 0.35, blue: 0.79)
    static let sea = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.23, green: 0.83, blue: 0.65, alpha: 1)
            : NSColor(red: 0, green: 0.39, blue: 0.29, alpha: 1)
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
    let returnToQueue: () -> Void
    @MotionPreference private var reduceMotion
    @Namespace private var highlight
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
                Text("swiftTorrent").font(.system(size: 18, weight: .bold))
                Spacer()
            }.padding(.leading, 14).padding(.top, 32).frame(height: 74)
                .background(WindowDragGestureArea())
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    link(nil)
                    ForEach([LibraryKind.tv, .movie, .other], id: \.self) { kind in
                        link(kind).padding(.leading, 14)
                    }
                    Divider().padding(.vertical, 16).padding(.horizontal, 11)
                    link(nil, organise: true)
                }.padding(.horizontal, 10).padding(.vertical, 18)
            }
            Throughput(samples: model.samples, showGraph: height >= 580)
            if model.sab.base != nil || model.sab.problem != nil {
                ServerMenu(model: model).padding(.horizontal, 17).padding(.bottom, 12)
            }
            Divider().padding(.horizontal, 16)
            HStack(spacing: 7) {
                Circle().fill(model.online ? Color.sea : .orange).frame(width: 7, height: 7)
                Text(model.online ? model.connection : "Connecting…").font(.caption).foregroundStyle(Color.supporting).lineLimit(1)
                Spacer()
                SettingsLink { Image(systemName: "gearshape").font(.title3) }.buttonStyle(.plain).help("Settings")
            }.padding(.horizontal, 17).frame(height: 48)
        }
    }

    private func link(_ kind: LibraryKind?, organise: Bool = false) -> some View {
        let active = model.showOrganiser == organise && (organise || filter.category == kind)
        let count = organise ? (model.audit.roots == model.auditRoots ? model.audit.proposals.count : 0) : model.items.count { kind == nil || $0.kind == kind }
        return Button {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.18)) {
                model.showOrganiser = organise
                if !organise {
                    returnToQueue()
                    filter.category = kind
                    if kind == nil { filter = TransferFilter() }
                }
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: organise ? "folder.badge.gearshape" : kind?.symbol ?? "tray.2")
                    .font(.system(size: 15, weight: .medium)).frame(width: 19)
                    .symbolEffect(.bounce, value: active && !reduceMotion)
                    .foregroundStyle(active ? Color.oceanInk : .supporting)
                Text(organise ? "Organise" : kind?.title ?? "All Transfers")
                    .fontWeight(active ? .semibold : .regular)
                Spacer(minLength: 2)
                if !organise || count > 0 {
                    Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(Color.supporting)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                }
            }
            .padding(.horizontal, 11).frame(height: kind == nil ? 38 : 34)
            .foregroundStyle(active ? Color.oceanInk : .primary)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 9).fill(Color.ocean.opacity(0.105))
                        .matchedGeometryEffect(id: "filter", in: highlight)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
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
            Text(title).foregroundStyle(Color.supporting)
            Spacer(minLength: 0)
            Text(rate(value)).fontWeight(.medium)
        }.font(.callout.monospacedDigit()).lineLimit(1)
    }
}
