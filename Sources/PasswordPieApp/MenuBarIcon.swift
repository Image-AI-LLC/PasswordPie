import AppKit
import PasswordPieCore

/// The selected B-keyhole pie, traced from `art/source/mark.svg` (24 units, y down).
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    /// How long the dot stays after an agent's request was let through by a standing permission.
    static let silentUseSeconds: TimeInterval = 5

    /// Where the dot sits (flipped, y down): the lower right, in a cut-out ring so it reads apart from the pie.
    static let dotCenter = NSPoint(x: 14.6, y: 14.6)
    static let dotRadius: CGFloat = 2.6

    /// PasswordPie Dev (`make install`) marks its pie, so the two apps can be told apart in the menu bar. By the name
    /// it shows, like everything else that tells them apart (`AppNamespace.appName`).
    static let marksDevelopmentBuild = AppNamespace.appName == AppNamespace.developmentName
    /// The mark (flipped, y down): a small square at the lower left, in a cut-out border. A square in the other corner,
    /// so it is never read as the silent-use dot.
    static let developmentMark = NSRect(x: 0.6, y: 12.2, width: 5.2, height: 5.2)

    /// The keyhole stays transparent; macOS supplies light/dark/highlighted tinting. `dot`: a small neutral dot (never
    /// orange: it is not a warning) after a silent use by an agent. `development`: PasswordPie Dev's mark.
    static func image(dot: Bool = false, development: Bool = marksDevelopmentBuild) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            path().fill()
            if development {
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(rect: developmentMark.insetBy(dx: -1.4, dy: -1.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(rect: developmentMark).fill()
            }
            if dot {
                let ring = dotRadius + 1.4
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: dotCenter.x - ring, y: dotCenter.y - ring, width: ring * 2, height: ring * 2)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: dotCenter.x - dotRadius, y: dotCenter.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static func path() -> NSBezierPath {
        let path = NSBezierPath()
        path.windingRule = .evenOdd
        appendRim(to: path)
        appendKeyhole(to: path)
        return scaled(path)
    }

    /// The scalloped outer pie alone, filled solid. It turns while a database decrypts.
    static func rimPath() -> NSBezierPath {
        let path = NSBezierPath()
        appendRim(to: path)
        return scaled(path)
    }

    /// The keyhole alone, so a turning rim can keep it still.
    static func keyholePath() -> NSBezierPath {
        let path = NSBezierPath()
        appendKeyhole(to: path)
        return scaled(path)
    }

    private static func scaled(_ path: NSBezierPath) -> NSBezierPath {
        path.transform(using: AffineTransform(scale: size.width / 24))
        return path
    }

    private static func appendRim(to path: NSBezierPath) {
        // The SVG's first 30 polygon vertices; exact quarter-turn copies give all 120.
        let quarter: [NSPoint] = [
            .init(x: 12.0000, y: 1.9000), .init(x: 12.5236, y: 2.0092),
            .init(x: 13.0196, y: 2.2989), .init(x: 13.4776, y: 2.6708),
            .init(x: 13.9119, y: 3.0055), .init(x: 14.3553, y: 3.2101),
            .init(x: 14.8416, y: 3.2546), .init(x: 15.3850, y: 3.1819),
            .init(x: 15.9675, y: 3.0888), .init(x: 16.5420, y: 3.0859),
            .init(x: 17.0500, y: 3.2531), .init(x: 17.4488, y: 3.6095),
            .init(x: 17.7336, y: 4.1084), .init(x: 17.9442, y: 4.6595),
            .init(x: 18.1530, y: 5.1664), .init(x: 18.4347, y: 5.5653),
            .init(x: 18.8336, y: 5.8470), .init(x: 19.3405, y: 6.0558),
            .init(x: 19.8916, y: 6.2664), .init(x: 20.3905, y: 6.5512),
            .init(x: 20.7469, y: 6.9500), .init(x: 20.9141, y: 7.4580),
            .init(x: 20.9112, y: 8.0325), .init(x: 20.8181, y: 8.6150),
            .init(x: 20.7454, y: 9.1584), .init(x: 20.7899, y: 9.6447),
            .init(x: 20.9945, y: 10.0881), .init(x: 21.3292, y: 10.5224),
            .init(x: 21.7011, y: 10.9804), .init(x: 21.9908, y: 11.4764)
        ]
        for turn in 0..<4 {
            for (index, vertex) in quarter.enumerated() {
                var point = vertex
                for _ in 0..<turn { point = NSPoint(x: 24 - point.y, y: point.x) }
                if turn == 0 && index == 0 { path.move(to: point) }
                else { path.line(to: point) }
            }
        }
        path.close()
    }

    private static func appendKeyhole(to path: NSBezierPath) {
        // M10.65 11.6 A3 3 0 1 1 13.35 11.6: the long, positive-sweep circle arc.
        // Cubics of at most 15 degrees keep radial error below 2e-8 SVG units.
        let radius: CGFloat = 3
        let center = NSPoint(x: 12, y: 11.6 - sqrt(radius * radius - 1.35 * 1.35))
        let start = atan2(11.6 - center.y, -1.35)
        let end = atan2(11.6 - center.y, 1.35) + 2 * .pi
        let segments = Int(ceil((end - start) / (.pi / 12)))
        let step = (end - start) / CGFloat(segments)
        let tangent = 4.0 / 3 * tan(step / 4) * radius
        path.move(to: NSPoint(x: 10.65, y: 11.6))
        for index in 0..<segments {
            let a = start + CGFloat(index) * step
            let b = a + step
            let p0 = NSPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a))
            let p1 = NSPoint(x: center.x + radius * cos(b), y: center.y + radius * sin(b))
            path.curve(to: p1,
                       controlPoint1: NSPoint(x: p0.x - tangent * sin(a), y: p0.y + tangent * cos(a)),
                       controlPoint2: NSPoint(x: p1.x + tangent * sin(b), y: p1.y - tangent * cos(b)))
        }
        path.line(to: NSPoint(x: 14.4, y: 16.6))
        // Q14.5 17 14 17, exactly converted from quadratic to cubic.
        path.curve(to: NSPoint(x: 14, y: 17),
                   controlPoint1: NSPoint(x: 14.4 + 0.1 * 2 / 3, y: 16.6 + 0.4 * 2 / 3),
                   controlPoint2: NSPoint(x: 14 + 0.5 * 2 / 3, y: 17))
        path.line(to: NSPoint(x: 10, y: 17))
        // Q9.5 17 9.6 16.6, exactly converted from quadratic to cubic.
        path.curve(to: NSPoint(x: 9.6, y: 16.6),
                   controlPoint1: NSPoint(x: 10 - 0.5 * 2 / 3, y: 17),
                   controlPoint2: NSPoint(x: 9.6 - 0.1 * 2 / 3, y: 16.6 + 0.4 * 2 / 3))
        path.close()
    }
}

// MARK: - Dual-Hit-Zone Status Item Badge (Live Agent Requests)

enum StatusItemMode: Equatable {
    case idle
    case dot
    case liveCount(Int, active: Bool)
}

enum StatusItemHitZone: Equatable {
    case pie
    case badge
}

extension MenuBarIcon {
    /// Horizontal split inside the expanded status item button: clicks left of this open Quick Access,
    /// clicks at or right of this open the Anchored Agent Request Review Panel.
    static let badgeHitSplitX: CGFloat = 24

    static func badgeText(for count: Int) -> String {
        count > 9 ? "9+" : "\(max(count, 1))"
    }

    static func statusItemWidth(for mode: StatusItemMode) -> CGFloat {
        switch mode {
        case .idle, .dot:
            return NSStatusItem.squareLength
        case .liveCount(let count, _):
            return count > 9 ? 54 : 48
        }
    }

    static func hitZone(atX x: CGFloat, mode: StatusItemMode) -> StatusItemHitZone {
        guard case .liveCount(let count, _) = mode, count > 0 else { return .pie }
        return x >= badgeHitSplitX ? .badge : .pie
    }
}

/// Custom dual-zone content view placed inside `statusItem.button` whenever live agent requests are waiting.
/// Keeps the Pie as a native macOS template `NSImageView` (auto-tinting for every wallpaper/appearance) while
/// rendering the crisp `#D6453A` red numeric badge beside it in an independent ~24pt hit target.
final class MenuBarStatusBadgeView: NSView {
    private let pieView = NSImageView()
    private var count: Int = 0
    private var active: Bool = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pieView.image = MenuBarIcon.image(dot: false)
        pieView.imageScaling = .scaleNone
        addSubview(pieView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(count: Int, active: Bool) {
        self.count = count
        self.active = active
        pieView.image = MenuBarIcon.image(dot: false)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let iconSize = MenuBarIcon.size
        pieView.frame = NSRect(
            x: 4,
            y: ((bounds.height - iconSize.height) / 2).rounded(),
            width: iconSize.width,
            height: iconSize.height
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard count > 0 else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let text = MenuBarIcon.badgeText(for: count)
        let pillWidth: CGFloat = count > 9 ? 22 : 16
        let pillHeight: CGFloat = 16
        let pillX = MenuBarIcon.badgeHitSplitX + ((bounds.width - MenuBarIcon.badgeHitSplitX - pillWidth) / 2).rounded()
        let pillY = ((bounds.height - pillHeight) / 2).rounded()
        let pillRect = NSRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)

        if active {
            let highlightRect = NSRect(
                x: MenuBarIcon.badgeHitSplitX,
                y: 2,
                width: max(0, bounds.width - MenuBarIcon.badgeHitSplitX - 2),
                height: max(0, bounds.height - 4)
            )
            let fill = isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.10)
            fill.setFill()
            NSBezierPath(roundedRect: highlightRect, xRadius: 5, yRadius: 5).fill()
        }

        let badgeColor = NSColor(srgbRed: isDark ? 0xE0 / 255.0 : 0xD6 / 255.0,
                                 green: isDark ? 0x46 / 255.0 : 0x45 / 255.0,
                                 blue: isDark ? 0x3B / 255.0 : 0x3A / 255.0,
                                 alpha: 1)
        badgeColor.setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: pillHeight / 2, yRadius: pillHeight / 2).fill()

        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let textRect = NSRect(
            x: pillRect.midX - size.width / 2,
            y: pillRect.midY - size.height / 2 - 0.5,
            width: size.width,
            height: size.height
        )
        (text as NSString).draw(in: textRect, withAttributes: attrs)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
