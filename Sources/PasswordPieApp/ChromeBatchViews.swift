import AppKit
import PasswordPieCore
import SwiftUI

/// `12 passwords changed in Chrome   Review   ×`, laid out like a menu row under the search field. Also the line about
/// the database on more than one Mac (`MergeNotice`), whose button has other words.
final class ChromeBatchRowView: NSView {
    static let height: CGFloat = 26
    private static let dismissWidth: CGFloat = 26
    private static let reviewPadding: CGFloat = 10
    static let reviewTitle = "Review"
    private static let dismissTitle = "×"

    var onReview: (() -> Void)?
    var onDismiss: (() -> Void)?
    private var summary: String?
    /// The button's words.
    private(set) var actionTitle = ChromeBatchRowView.reviewTitle
    /// Optional red numeric badge drawn left of `summary` (live agent requests waiting).
    private var badgeCount: Int = 0

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    /// The panel moves by its background; without this a press here starts a drag and the click never arrives.
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ summary: String?, action: String = ChromeBatchRowView.reviewTitle, badgeCount: Int = 0) {
        guard summary != self.summary || action != actionTitle || badgeCount != self.badgeCount else { return }
        self.summary = summary
        actionTitle = action
        self.badgeCount = badgeCount
        setAccessibilityElement(summary != nil)
        setAccessibilityRole(.group)
        setAccessibilityLabel(summary)
        needsDisplay = true
    }

    private var font: NSFont { NSFont.menuFont(ofSize: 12) }

    private var dismissRect: NSRect {
        NSRect(x: bounds.width - Self.dismissWidth, y: 0, width: Self.dismissWidth, height: bounds.height)
    }

    private var reviewRect: NSRect {
        let width = ceil(MenuListView.textWidth(actionTitle, font)) + Self.reviewPadding
        return NSRect(x: dismissRect.minX - width, y: 0, width: width, height: bounds.height)
    }

    /// Runs when released over the same control, like a menu item.
    override func mouseDown(with event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil)
        let target = reviewRect.contains(start) ? reviewRect : dismissRect.contains(start) ? dismissRect : nil
        guard let target else { return }
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard next.type == .leftMouseUp else { continue }
            if target.contains(convert(next.locationInWindow, from: nil)) {
                if target == reviewRect { onReview?() } else { onDismiss?() }
            }
            return
        }
    }

    override func accessibilityChildren() -> [Any]? {
        [
            element(actionTitle, rect: reviewRect) { [weak self] in self?.onReview?() },
            element("Dismiss", rect: dismissRect) { [weak self] in self?.onDismiss?() }
        ]
    }

    private func element(_ title: String, rect: NSRect, press: @escaping () -> Void) -> NSAccessibilityElement {
        let element = PressableElement()
        element.setAccessibilityRole(.button)
        element.setAccessibilityFrame(window?.convertToScreen(convert(rect, to: nil)) ?? rect)
        element.setAccessibilityLabel(title)
        element.setAccessibilityParent(self)
        element.press = press
        return element
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let summary else { return }
        menuInk(0.03).setFill()
        bounds.fill()
        menuInk(0.25).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        let row = bounds
        func draw(_ text: String, x: CGFloat, width: CGFloat, color: NSColor, weight: NSFont? = nil) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let usedFont = weight ?? font
            let lineHeight = ceil(usedFont.ascender - usedFont.descender + usedFont.leading)
            let rect = NSRect(x: x, y: row.midY - lineHeight / 2, width: max(width, 0), height: lineHeight)
            (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: [.font: usedFont, .foregroundColor: color, .paragraphStyle: style])
        }
        let review = reviewRect
        var textX: CGFloat = 12
        if badgeCount > 0 {
            let label = MenuBarIcon.badgeText(for: badgeCount)
            let pillWidth: CGFloat = badgeCount > 9 ? 20 : 15
            let pillHeight: CGFloat = 15
            let pillRect = NSRect(x: textX, y: (row.midY - pillHeight / 2).rounded(), width: pillWidth, height: pillHeight)
            NSColor(srgbRed: 0xD6 / 255.0, green: 0x45 / 255.0, blue: 0x3A / 255.0, alpha: 1).setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: pillHeight / 2, yRadius: pillHeight / 2).fill()
            let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: NSColor.white]
            let size = (label as NSString).size(withAttributes: attrs)
            (label as NSString).draw(
                in: NSRect(x: pillRect.midX - size.width / 2, y: pillRect.midY - size.height / 2 - 0.5, width: size.width, height: size.height),
                withAttributes: attrs
            )
            textX = pillRect.maxX + 7
        }
        draw(summary, x: textX, width: review.minX - textX - 4, color: MenuPalette.text)
        draw(actionTitle, x: review.minX + Self.reviewPadding / 2, width: review.width, color: MenuPalette.caret)
        draw(Self.dismissTitle, x: dismissRect.minX + 9, width: dismissRect.width - 9, color: MenuPalette.secondaryText, weight: NSFont.menuFont(ofSize: 14))
    }
}

private final class PressableElement: NSAccessibilityElement {
    var press: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        press?()
        return true
    }
}

/// Which accounts a batch would change. Read-only: passwords never appear here.
struct ChromeBatchReviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: VaultSession
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let batch = session.chromeBatch {
                Text(batch.summary).font(.system(size: 13, weight: .semibold))
                Text("These accounts have a newer password in Chrome. Your saved passwords move to previous passwords. Chrome isn't changed.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(batch.accounts) { account in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(account.title).font(.system(size: 13)).lineLimit(1)
                                if !account.username.isEmpty {
                                    Text(account.username).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5)
                            .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
                        }
                    }
                }
                .frame(height: min(CGFloat(batch.accounts.count) * 42, 280))
                if !session.chromeBatchError.isEmpty {
                    Text(session.chromeBatchError).font(.system(size: 11)).foregroundStyle(Palette.error(dark: colorScheme == .dark))
                }
                HStack {
                    Spacer()
                    Button(batch.applyTitle) { session.applyChromeBatch() }
                        .buttonStyle(BrandPrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(Palette.windowSurface(dark: colorScheme == .dark))
        .onChange(of: session.chromeBatch) { _, batch in
            if batch == nil { close() }
        }
    }
}
