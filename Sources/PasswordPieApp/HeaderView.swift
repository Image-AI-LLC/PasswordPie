import AppKit
import SwiftUI

@MainActor
protocol HeaderDelegate: AnyObject {
    func headerSearchChanged(_ text: String)
    func headerKey(_ key: MenuKey) -> Bool
    func headerShortcut(_ shortcut: QuickAccessShortcut) -> Bool
    func headerEscape()
    func headerLogoClicked(_ view: NSView)
    func headerGearClicked(_ view: NSView)
}

/// The search field that owns the keyboard. Arrow keys, Tab, Return and Escape go to the menu; everything else is text.
final class SearchField: NSTextField {
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        defer { superview?.needsDisplay = true }
        return super.becomeFirstResponder()
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        superview?.needsDisplay = true
    }
}

/// The button hit areas flank an inset search field. The bottom band separates browsing groups.
final class HeaderView: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 45
    weak var delegate: HeaderDelegate?
    let searchField = SearchField()
    private let logo = NSButton()
    private let gear = NSButton()
    var showsSeparator = true {
        didSet { if oldValue != showsSeparator { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .minYMargin]

        logo.setAccessibilityLabel("PasswordPie menu")
        logo.isBordered = false
        logo.image = Self.logoImage
        logo.imageScaling = .scaleProportionallyDown
        logo.target = self
        logo.action = #selector(logoClicked)
        logo.focusRingType = .none
        logo.refusesFirstResponder = true
        addSubview(logo)

        searchField.setAccessibilityLabel("Search PasswordPie")
        searchField.isBordered = false
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 16)
        searchField.textColor = MenuPalette.text
        searchField.placeholderAttributedString = NSAttributedString(
            string: "Search PasswordPie",
            attributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: MenuPalette.secondaryText]
        )
        searchField.cell?.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        searchField.delegate = self
        addSubview(searchField)

        gear.setAccessibilityLabel("Settings")
        gear.isBordered = false
        gear.image = MenuIcons.symbol("gearshape", color: MenuPalette.secondaryText, size: 16)
        gear.imageScaling = .scaleProportionallyDown
        gear.target = self
        gear.action = #selector(gearClicked)
        gear.focusRingType = .none
        gear.refusesFirstResponder = true
        addSubview(gear)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Own-brand pie, rendered once and tinted by AppKit for the current appearance.
    @MainActor
    private static let logoImage: NSImage? = {
        let renderer = ImageRenderer(content: PasswordPieMark(size: 32))
        renderer.scale = 2
        let image = renderer.nsImage
        return image
    }()

    private var searchWell: NSRect {
        NSRect(x: 38, y: 5, width: max(bounds.width - 76, 72), height: 31)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        logo.frame = NSRect(x: 4, y: 4, width: 32, height: 32)
        searchField.frame = NSRect(x: searchWell.minX + 25, y: 10, width: searchWell.width - 32, height: 22)
        gear.frame = NSRect(x: width - 34, y: 5, width: 30, height: 30)
    }

    override func mouseDown(with event: NSEvent) {
        // The magnifier and padding are also part of the search field.
        if searchWell.contains(convert(event.locationInWindow, from: nil)) {
            window?.makeFirstResponder(searchField)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let editing = searchField.currentEditor() != nil
        let outline = NSBezierPath(roundedRect: searchWell, xRadius: 8, yRadius: 8)
        MenuPalette.searchSurface.setFill()
        outline.fill()
        (editing ? MenuPalette.caret : MenuPalette.searchBorder).setStroke()
        outline.lineWidth = editing ? 1.5 : 1
        outline.stroke()
        let icon = MenuIcons.symbol("magnifyingglass", color: MenuPalette.secondaryText, size: 13)
        icon?.draw(in: NSRect(x: 45, y: 14, width: 13, height: 13), from: .zero, operation: .sourceOver,
                   fraction: 1, respectFlipped: true, hints: nil)
        guard showsSeparator else { return }
        menuInk(0.16).setFill()
        NSRect(x: 10, y: bounds.height - 3, width: bounds.width - 20, height: 1).fill()
    }

    @objc private func logoClicked() { delegate?.headerLogoClicked(logo) }
    @objc private func gearClicked() { delegate?.headerGearClicked(gear) }

    func controlTextDidChange(_ notification: Notification) {
        delegate?.headerSearchChanged(searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
            return delegate?.headerKey(.up) ?? false
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            return delegate?.headerKey(.down) ?? false
        case #selector(NSResponder.moveRight(_:)):
            return delegate?.headerKey(.right) ?? false
        case #selector(NSResponder.moveLeft(_:)):
            return delegate?.headerKey(.left) ?? false
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertLineBreak(_:)):
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            let press = QuickAccessKeyPress(
                key: "\r",
                command: flags.contains(.command),
                shift: flags.contains(.shift),
                option: flags.contains(.option),
                control: flags.contains(.control)
            )
            if let shortcut = quickAccessShortcut(press) {
                return delegate?.headerShortcut(shortcut) ?? false
            }
            return delegate?.headerKey(.enter) ?? false
        case #selector(NSResponder.cancelOperation(_:)):
            delegate?.headerEscape()
            return true
        default:
            return false
        }
    }
}
