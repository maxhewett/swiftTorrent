import SwiftUI

extension Color {
    // Text on selected surfaces needs more contrast than the accent used for fills.
    static let oceanInk = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.51, green: 0.79, blue: 1, alpha: 1)
            : NSColor(red: 0.025, green: 0.30, blue: 0.66, alpha: 1)
    })
    static let queueHighlight = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.105, green: 0.20, blue: 0.30, alpha: 1)
            : NSColor(red: 0.88, green: 0.93, blue: 1, alpha: 1)
    })
    static let supporting = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.73, green: 0.78, blue: 0.84, alpha: 1)
            : NSColor(red: 0.29, green: 0.34, blue: 0.41, alpha: 1)
    })
}

struct RowSurface: ViewModifier {
    let selected: Bool
    @State private var over = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .background(selected ? Color.queueHighlight : Color.primary.opacity(over ? 0.042 : 0))
            .overlay(alignment: .leading) {
                if selected && contrast == .increased {
                    Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(Color.oceanInk)
                        .frame(width: 12).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onHover { over = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Shared control for the inspector, toolbar and add sheet. The highlight
/// tracks the selected button, including when its label changes width.
struct ChoiceStrip<Value: Hashable>: View {
    struct Option: Identifiable {
        let id: Value
        let title: String
        let symbol: String?
        let shortcut: KeyEquivalent?

        init(_ id: Value, _ title: String, _ symbol: String? = nil, shortcut: KeyEquivalent? = nil) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.shortcut = shortcut
        }
    }

    @Binding var selection: Value
    var compact = false
    let options: [Option]
    @Namespace private var motion
    @MotionPreference private var reduceMotion
    @State private var hovered: Value?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                if let key = option.shortcut {
                    choice(option).keyboardShortcut(key)
                } else {
                    choice(option)
                }
            }
        }
        .padding(3)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 11))
        .animation(reduceMotion ? nil : .settle, value: selection)
        .accessibilityElement(children: .contain)
    }

    private func choice(_ option: Option) -> some View {
        let active = selection == option.id
        return Button {
            selection = option.id
        } label: {
            HStack(spacing: 6) {
                if let symbol = option.symbol { Image(systemName: symbol) }
                if !compact { Text(option.title).lineLimit(1) }
            }
            .font(.system(size: compact ? 13 : 12, weight: .semibold))
            .foregroundStyle(active ? Color.oceanInk : .supporting)
            .frame(width: compact ? 33 : nil, height: compact ? 26 : 29)
            .frame(maxWidth: compact ? nil : .infinity)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.oceanInk.opacity(0.21)))
                        .shadow(color: .black.opacity(0.11), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "choice", in: motion)
                } else if hovered == option.id {
                    RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.05))
                }
            }
            .contentShape(Rectangle())
        }
        .onHover { hovered = $0 ? option.id : nil }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(option.title + (option.shortcut.map { "  ⌘\($0.character)" } ?? ""))
    }
}
