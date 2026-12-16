import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

/// Small local illustrations. The same series keeps the same artwork as
/// episodes arrive, without fetching images or exposing titles to a service.
struct Cover: View, Equatable {
    let key: Int
    let width: CGFloat

    init(key: Int, width: CGFloat) {
        self.key = key
        self.width = width
    }

    init(_ item: Item, width: CGFloat) {
        key = item.kind == .other ? -1 : item.title.utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 } / 23
        self.width = width
    }

    var body: some View {
        let frame = RoundedRectangle(cornerRadius: width * 0.14, style: .continuous)
        ZStack {
            if key < 0 {
                LinearGradient(colors: [.blue.opacity(0.18), .blue.opacity(0.06)], startPoint: .top, endPoint: .bottom)
                Image(systemName: "doc.fill").font(.system(size: width * 0.51)).foregroundStyle(.blue.gradient)
            } else {
                Canvas { context, size in
                    context.scaleBy(x: size.width / 80, y: size.height / 104)
                    landscape(&context)
                }
            }
        }.frame(width: width, height: width * 1.3)
            .clipShape(frame).overlay(frame.strokeBorder(.primary.opacity(0.09), lineWidth: 0.7))
            .accessibilityHidden(true)
    }

    private func landscape(_ g: inout GraphicsContext) {
        let colors: [UInt32] = switch key % 7 {
        case 0: [0x11326b, 0x33ace1, 0xffdda2, 0x22749c, 0x092849]
        case 1: [0x682247, 0xf97459, 0xffce7e, 0xb54646, 0x391b3b]
        case 2: [0x122d46, 0x249b96, 0xc6f3c1, 0x15706b, 0x062f37]
        case 3: [0x292161, 0x8b63ce, 0xffb6ae, 0x583e97, 0x19163c]
        case 4: [0x2d1c32, 0xbc5735, 0xffd763, 0x9c3c22, 0x311325]
        case 5: [0x0d1539, 0x265fc9, 0x6bdbeb, 0x194083, 0x0b1235]
        default: [0x302052, 0xb05491, 0xffae80, 0x863e73, 0x271537]
        }
        let c = colors.map { Color(red: Double($0 >> 16) / 255, green: Double(($0 >> 8) & 255) / 255, blue: Double($0 & 255) / 255) }
        let bounds = Path(CGRect(x: 0, y: 0, width: 80, height: 104))
        let sun = CGPoint(x: key % 2 == 0 ? 52 : 28, y: 34 + CGFloat(key % 13))
        g.fill(bounds, with: .linearGradient(Gradient(colors: Array(c.prefix(3))), startPoint: .zero, endPoint: CGPoint(x: 0, y: 70)))
        g.fill(bounds, with: .radialGradient(Gradient(colors: [.white.opacity(0.6), .clear]), center: sun, startRadius: 6, endRadius: 34))
        g.fill(Path(ellipseIn: CGRect(x: sun.x - 13, y: sun.y - 13, width: 26, height: 26)), with: .color(.white.opacity(0.89)))
        for i in 0..<14 {
            let x = (key + i * 43) % 80, y = (key + i * i * 3) % 28
            g.fill(Path(ellipseIn: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.35, height: 1.35)), with: .color(.white.opacity(0.72)))
        }
        for layer in 0..<3 {
            var ridge = Path()
            ridge.move(to: CGPoint(x: 0, y: 104))
            for i in 0...10 {
                let base = 53 + layer * 15
                let y = CGFloat(base + (i * i * 7 + key + i * 17 + layer * 5) % 13)
                let x = CGFloat(i * 8)
                if key % 3 == 1 {
                    ridge.addLine(to: CGPoint(x: x, y: y))
                    ridge.addLine(to: CGPoint(x: x + 8, y: y))
                } else {
                    ridge.addLine(to: CGPoint(x: x, y: y - abs(x - sun.x) * 0.36))
                }
            }
            ridge.addLine(to: CGPoint(x: 80, y: 104))
            ridge.closeSubpath()
            g.fill(ridge, with: .color(layer == 2 ? c[4] : c[3].opacity(layer == 0 ? 0.54 : 0.85)))
        }
        if key % 3 == 1 {
            for i in 0..<15 {
                let x = (i * 17 + key) % 75, y = 79 + (i * 13) % 23
                g.fill(Path(CGRect(x: x, y: y, width: 2, height: 2)), with: .color(c[2]))
            }
        } else if key % 3 == 0 {
            for (x, h) in [(11, 45), (21, 29), (68, 35), (75, 49)] {
                var pine = Path()
                pine.move(to: CGPoint(x: x, y: 104 - h))
                pine.addLine(to: CGPoint(x: x - 9, y: 105))
                pine.addLine(to: CGPoint(x: x + 9, y: 105))
                g.fill(pine, with: .color(c[4]))
            }
        }
    }
}
