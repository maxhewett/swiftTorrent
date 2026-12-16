import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

/// The hit area stays put while the image and its controls travel at different
/// depths. Only the cover under the pointer receives motion updates.
struct FocusCover<Controls: View>: View {
    let item: Item
    let width: CGFloat
    let model: ClientModel
    var stack = false
    @ViewBuilder let controls: () -> Controls

    @MotionPreference private var reduceMotion
    @State private var pointer: CGPoint?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let lifted = pointer != nil && !reduceMotion
        let x = lifted ? pointer?.x ?? 0 : 0
        let y = lifted ? pointer?.y ?? 0 : 0
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        ZStack {
            if stack {
                ForEach(1...2, id: \.self) { layer in
                    shape.fill(.secondary.opacity(0.28))
                        .padding(.horizontal, CGFloat(6 * layer))
                        .rotationEffect(.degrees(lifted ? (layer == 1 ? -3 : 3) : 0), anchor: .bottom)
                        .offset(x: -x * 2, y: CGFloat(-4 * layer))
                }
            }
            Poster(item: item, width: width, artwork: model.artwork)
                .scaleEffect(lifted ? 1.012 : 1)
                .offset(x: -x * width * 0.005, y: -y * width * 0.007)
                .overlay {
                    if !reduceTransparency {
                        RadialGradient(colors: [.white.opacity(0.32), .white.opacity(0.09), .clear],
                                       center: UnitPoint(x: 0.5 + x * 0.62, y: 0.32 + y * 0.56),
                                       startRadius: 0, endRadius: width * 0.91)
                            .opacity(lifted ? 1 : 0).allowsHitTesting(false)
                    }
                }
                .overlay { controls() }
                .clipShape(shape)
                .shadow(color: .black.opacity(lifted ? 0.29 : 0.14),
                        radius: lifted ? 8 : 3, x: -x * 4, y: lifted ? 6 - y * 3 : 2)
                .rotation3DEffect(.degrees(-y * 4), axis: (x: 1, y: 0, z: 0), perspective: 0.52)
                .rotation3DEffect(.degrees(x * 5), axis: (x: 0, y: 1, z: 0), perspective: 0.52)
                .scaleEffect(lifted ? 1.018 : 1)
                .offset(y: lifted ? -min(5, width * 0.023) : 0)
        }
        .frame(width: width, height: width * 1.5)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard !reduceMotion else { return }
            switch phase {
            case .active(let point):
                let next = CGPoint(x: min(1, max(-1, 2 * point.x / width - 1)),
                                   y: min(1, max(-1, 2 * point.y / (width * 1.5) - 1)))
                guard next != pointer else { return }
                withAnimation(pointer == nil ? .spring(duration: 0.28, bounce: 0.13) :
                              .interactiveSpring(response: 0.15, dampingFraction: 0.88)) { pointer = next }
            case .ended:
                guard pointer != nil else { return }
                withAnimation(.spring(duration: 0.38, bounce: 0.18)) { pointer = nil }
            }
        }
        .onChange(of: reduceMotion) { pointer = nil }
        .onDisappear { pointer = nil }
    }
}
