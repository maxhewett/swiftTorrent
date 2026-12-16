import AppKit
#if canImport(TorrentKit)
import TorrentKit
#endif

struct DockSettings: Equatable {
    enum Style: String, CaseIterable {
        case auto, colorful, dark, tinted, translucent
    }
    var overlay: Bool
    var badge: Bool
    var metric: DockReading.Metric
    var style: Style

    // Keep the original preference names and defaults for pre-1.0 installations.
    init(_ defaults: UserDefaults = .standard) {
        overlay = defaults.object(forKey: "swiftTorrent.settings.dockShowTransferOverlay") as? Bool ?? true
        badge = defaults.object(forKey: "swiftTorrent.settings.dockShowActiveCountBadge") as? Bool ?? true
        metric = .init(rawValue: defaults.string(forKey: "swiftTorrent.settings.dockOverlayMetricMode") ?? "") ?? .both
        style = .init(rawValue: defaults.string(forKey: "swiftTorrent.settings.dockOverlayStyleMode") ?? "") ?? .auto
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(overlay, forKey: "swiftTorrent.settings.dockShowTransferOverlay")
        defaults.set(badge, forKey: "swiftTorrent.settings.dockShowActiveCountBadge")
        defaults.set(metric.rawValue, forKey: "swiftTorrent.settings.dockOverlayMetricMode")
        defaults.set(style.rawValue, forKey: "swiftTorrent.settings.dockOverlayStyleMode")
    }
}

@MainActor
final class DockDisplay {
    var settings = DockSettings()
    private struct Frame: Equatable {
        let badge, first, second: String?
        let style: DockSettings.Style
    }
    private var last: Frame?

    func update(_ reading: DockReading) {
        let tile = NSApp.dockTile
        let badge = settings.badge && reading.count > 0 ? String(reading.count) : nil
        let lines = settings.overlay ? reading.lines(settings.metric) : nil
        var style = settings.style
        if style == .auto {
            if NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua { style = .dark }
            else { style = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? .translucent : .colorful }
        }
        let next = Frame(badge: badge, first: lines?.0, second: lines?.1, style: style)
        guard next != last else { return }
        if last?.badge != badge { tile.badgeLabel = badge }
        if let lines {
            let view = tile.contentView as? DockTelemetryView ?? DockTelemetryView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
            if tile.contentView !== view { tile.contentView = view }
            view.styleMode = style
            view.line1Text = lines.0
            view.line2Text = lines.1
        } else if tile.contentView != nil {
            tile.contentView = nil
        }
        last = next
        tile.display()
    }
}

// Original 0.35 Dock artwork and geometry.

private final class DockTelemetryView: NSView {
    var line1Text: String = "↓ 0B/s" {
        didSet { needsDisplay = true }
    }
    var line2Text: String? = "↑ 0B/s" {
        didSet { needsDisplay = true }
    }
    var styleMode: DockSettings.Style = .colorful {
        didSet { needsDisplay = true }
    }

    private let iconImage: NSImage = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        iconImage.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1.0)

        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ]

        let second = line2Text ?? ""
        let sampleWidth = max((line1Text as NSString).size(withAttributes: attrs).width, (second as NSString).size(withAttributes: attrs).width)
        let stripWidth = min(bounds.width - 16, max(72, sampleWidth + 14))
        let stripHeight: CGFloat = line2Text == nil ? 24 : 36
        let stripRect = NSRect(
            x: 6,
            y: 6,
            width: stripWidth,
            height: stripHeight
        )

        let badgePath = NSBezierPath(roundedRect: stripRect, xRadius: 8, yRadius: 8)
        NSColor.black.withAlphaComponent(0.22).setFill()
        let shadowRect = stripRect.offsetBy(dx: 0, dy: -1)
        NSBezierPath(roundedRect: shadowRect, xRadius: 8, yRadius: 8).fill()

        let gradient: NSGradient
        switch styleMode {
        case .colorful:
            gradient = NSGradient(colors: [NSColor.systemGreen.withAlphaComponent(0.96), NSColor.systemMint.withAlphaComponent(0.9)])!
        case .dark:
            gradient = NSGradient(colors: [NSColor(calibratedWhite: 0.18, alpha: 0.95), NSColor(calibratedWhite: 0.08, alpha: 0.95)])!
        case .tinted:
            let tint = NSColor.controlAccentColor
            gradient = NSGradient(colors: [tint.withAlphaComponent(0.95), tint.blended(withFraction: 0.35, of: .black)?.withAlphaComponent(0.9) ?? tint.withAlphaComponent(0.9)])!
        case .translucent:
            gradient = NSGradient(colors: [NSColor.windowBackgroundColor.withAlphaComponent(0.72), NSColor.windowBackgroundColor.withAlphaComponent(0.58)])!
        case .auto:
            gradient = NSGradient(colors: [NSColor.systemGreen.withAlphaComponent(0.96), NSColor.systemMint.withAlphaComponent(0.9)])!
        }
        gradient.draw(in: badgePath, angle: 90)
        NSColor.white.withAlphaComponent(0.14).setStroke()
        badgePath.lineWidth = 1
        badgePath.stroke()

        if line2Text != nil {
            let dividerY = stripRect.midY
            let dividerRect = NSRect(x: stripRect.minX + 6, y: dividerY, width: stripRect.width - 12, height: 1)
            NSColor.white.withAlphaComponent(0.12).setFill()
            dividerRect.fill()
        }

        if let secondLine = line2Text {
            let topRect = NSRect(x: stripRect.minX + 2, y: stripRect.midY + 1, width: stripRect.width - 4, height: stripRect.height / 2 - 2)
            let bottomRect = NSRect(x: stripRect.minX + 2, y: stripRect.minY + 1, width: stripRect.width - 4, height: stripRect.height / 2 - 2)
            line1Text.draw(in: topRect, withAttributes: attrs)
            secondLine.draw(in: bottomRect, withAttributes: attrs)
        } else {
            let singleRect = NSRect(x: stripRect.minX + 2, y: stripRect.minY + 3, width: stripRect.width - 4, height: stripRect.height - 6)
            line1Text.draw(in: singleRect, withAttributes: attrs)
        }
    }
}
