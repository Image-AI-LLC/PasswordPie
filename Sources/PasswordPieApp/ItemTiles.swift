import AppKit
import PasswordPieCore
import SwiftUI

/// The outline glyph of a kind: in New Item's submenu, on a type tile, and bare on a selected menu row.
/// DESIGN.md, "Type tile".
func kindGlyph(_ kind: ItemCategory) -> String {
    switch kind {
    case .login: return "key.horizontal"
    case .creditCard: return "creditcard"
    case .identity: return "person"
    case .secureNote: return "doc.plaintext"
    case .password: return "lock"
    case .document: return "doc"
    case .cryptoWallet: return "wallet.pass"
    }
}

/// The glyph the gear menu's New Item submenu shows beside a kind.
func newItemSymbol(_ kind: ItemCategory) -> String { kindGlyph(kind) }

/// A tinted square with the kind's glyph, or an identity's initials: what stands for an item that has no website.
/// A login keeps its site icon. DESIGN.md, "Type tile".
enum TypeTile {
    /// The tile's fill and its glyph's ink, for light and dark.
    static func colors(_ kind: ItemCategory) -> (fill: NSColor, ink: NSColor) {
        switch kind {
        case .creditCard, .cryptoWallet:
            return (.palette(light: 0xD18A32, dark: 0xD18A32, alpha: 0.22), .palette(light: 0x7A4508, dark: 0xF0B36A))
        case .identity:
            return (.palette(light: 0xB8694A, dark: 0xB8694A, alpha: 0.22), .palette(light: 0x7E3A22, dark: 0xE8A184))
        case .secureNote, .document:
            return (.palette(light: 0xD9A520, dark: 0xD9A520, alpha: 0.26), .palette(light: 0x6A4C06, dark: 0xEAC45A))
        case .login, .password:
            return (.palette(light: 0xEE8C32, dark: 0xEE8C32, alpha: 0.18), .palette(light: 0xA65312, dark: 0xF6B469))
        }
    }

    /// "EC" for Emily Chen: the first letters of the first two words. Empty when the title has no letters.
    static func initials(_ title: String) -> String {
        let words = title.split { $0.isWhitespace || $0 == "·" || $0 == "-" }.filter { $0.first?.isLetter == true }
        return words.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }

    /// Whether a menu row or a details header shows a tile for this item rather than its site icon.
    static func applies(to category: ItemCategory?) -> Bool {
        guard let category else { return false }
        return category != .login
    }

    private static var cache: [String: NSImage] = [:]

    /// The tile at `side` points. `selected` draws only the glyph, in the selection's ink: the tile would be a second
    /// orange square on the orange bar.
    @MainActor
    static func image(_ kind: ItemCategory, title: String, side: CGFloat, selected: Bool = false) -> NSImage {
        let letters = kind == .identity ? initials(title) : ""
        let key = "\(kind)|\(letters)|\(side)|\(selected)"
        if let cached = cache[key] { return cached }
        let (fill, ink) = colors(kind)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let color = selected ? MenuPalette.selectionInk : ink
            if !selected {
                let radius = side * 0.24
                fill.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                MenuPalette.ink(0.10).setStroke()
                let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
                edge.lineWidth = 1
                edge.stroke()
            }
            if !letters.isEmpty {
                let font = NSFont.systemFont(ofSize: side * (selected ? 0.47 : 0.39), weight: .bold)
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let size = (letters as NSString).size(withAttributes: attributes)
                (letters as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
            } else {
                let config = NSImage.SymbolConfiguration(pointSize: side * (selected ? 0.8 : 0.5), weight: .medium)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
                if let glyph = NSImage(systemSymbolName: kindGlyph(kind), accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                    let size = glyph.size
                    glyph.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
                }
            }
            return true
        }
        // Drawn again on every use, so the colours follow the appearance.
        image.cacheMode = .never
        cache[key] = image
        return image
    }
}

/// The type tile in SwiftUI, redrawn for the window's appearance.
struct TypeTileView: View {
    @Environment(\.colorScheme) private var colorScheme
    var kind: ItemCategory
    var title: String
    var side: CGFloat

    var body: some View {
        Image(nsImage: TypeTile.image(kind, title: title, side: side))
            .frame(width: side, height: side)
            .id(colorScheme)
            .accessibilityHidden(true)
    }
}

/// A login's site icon, or the type tile of any other item.
struct ItemIconView: View {
    var category: ItemCategory
    var host: String?
    var title: String
    var side: CGFloat

    var body: some View {
        if TypeTile.applies(to: category) {
            TypeTileView(kind: category, title: title, side: side)
        } else {
            SiteIconView(host: host, title: title, side: side)
        }
    }
}
