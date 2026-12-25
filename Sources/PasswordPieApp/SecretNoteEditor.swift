import AppKit
import PasswordPieCore
import SwiftUI

// MARK: A secure note with secrets in it (docs/UX.md, "A form for each kind of item")

/// One secret in the note's text. A class, so two secrets side by side stay two: attributes compare by identity.
final class NoteSecretToken: NSObject {
    /// The field it was read from; nil for one marked since.
    let key: String?

    init(key: String?) {
        self.key = key
    }
}

extension NSAttributedString.Key {
    static let noteSecret = NSAttributedString.Key("PasswordPieNoteSecret")
}

/// What the note's toolbar and the editor's Save need from the text view.
@MainActor
final class SecretNoteModel: ObservableObject {
    /// Secrets show as dots until clicked. On by default.
    @Published var conceal = true {
        didSet { if conceal != oldValue { textView?.concealChanged() } }
    }
    @Published private(set) var hasSelection = false
    /// The text view has the keyboard: its field shows the focus outline.
    @Published fileprivate(set) var focused = false
    /// The selection is all secret: the button takes the mark off.
    @Published private(set) var selectionIsSecret = false
    private(set) var loaded = false
    fileprivate var text = ""
    fileprivate var spans: [NoteSecrets.Span] = []
    fileprivate weak var textView: SecretNoteTextView?

    /// The text view may already be on screen, empty: the editor reads the item when it appears, after making its views.
    func load(_ entry: VaultEntry) {
        (text, spans) = NoteSecrets.read(entry)
        loaded = true
        textView?.load(text: text, spans: spans)
    }

    /// The text and where its secrets are, as typed so far.
    var current: (text: String, spans: [NoteSecrets.Span]) {
        guard let storage = textView?.textStorage else { return (text, spans) }
        return SecretNoteModel.spans(of: storage)
    }

    static func spans(of storage: NSAttributedString) -> (text: String, spans: [NoteSecrets.Span]) {
        var spans: [NoteSecrets.Span] = []
        storage.enumerateAttribute(.noteSecret, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let token = value as? NoteSecretToken else { return }
            spans.append(NoteSecrets.Span(range: range, key: token.key))
        }
        return (storage.string, spans)
    }

    /// Marks the selection as a secret, or takes the mark off when it is all secret already.
    func toggleMark() {
        textView?.toggleMark()
    }

    fileprivate func selectionChanged(hasSelection: Bool, isSecret: Bool) {
        if self.hasSelection != hasSelection { self.hasSelection = hasSelection }
        if selectionIsSecret != isSecret { selectionIsSecret = isSecret }
    }
}

/// Selected text: Mark secret ⌘⇧S, and Conceal secrets at the end.
struct SecretNoteToolbar: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: SecretNoteModel

    var body: some View {
        let dark = colorScheme == .dark
        HStack(spacing: 0) {
            Text("Selected text")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.secondaryText(dark: dark))
                .padding(.leading, 2)
                .frame(width: 88, alignment: .leading)
                .accessibilityHidden(true)
            Button { model.toggleMark() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "key.horizontal").font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                    Text(model.selectionIsSecret ? "Unmark secret" : "Mark secret")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.text(dark: dark))
                    Text("⌘⇧S").font(.system(size: 12)).foregroundStyle(Palette.text(dark: dark))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(!model.hasSelection)
            .opacity(model.hasSelection ? 1 : 0.55)
            .help("Select text in the note, then mark it secret: it is kept as a hidden field.")
            .accessibilityLabel(model.selectionIsSecret ? "Unmark secret" : "Mark selected text secret")
            Spacer(minLength: 8)
            Toggle(isOn: $model.conceal) {
                HStack(spacing: 5) {
                    Image(systemName: "eye.slash").font(.system(size: 11)).foregroundStyle(Palette.secondaryText(dark: dark))
                    Text("Conceal secrets").font(.system(size: 12)).foregroundStyle(Palette.text(dark: dark))
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .accessibilityLabel("Conceal secrets")
        }
        .frame(height: 16)
    }
}

/// The note's white text area: secrets in a small monospaced chip, dots while concealed.
struct SecretNoteEditor: NSViewRepresentable {
    @ObservedObject var model: SecretNoteModel
    var height: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = SecretNoteLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let textView = SecretNoteTextView(frame: .zero, textContainer: container)
        textView.model = model
        layout.delegate = textView
        layout.owner = textView
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 9, height: 10)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        // A note holds secrets: nothing rewrites them as they are typed, and no text service reads them.
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        if #available(macOS 15.0, *) { textView.writingToolsBehavior = .none }
        textView.insertionPointColor = MenuPalette.editorCaret
        textView.selectedTextAttributes = [.backgroundColor: MenuPalette.editorSelection]
        textView.setAccessibilityLabel("Note")
        textView.delegate = textView
        textView.load(text: model.text, spans: model.spans)
        model.textView = textView

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? SecretNoteTextView)?.model = model
    }
}

final class SecretNoteTextView: NSTextView, NSTextViewDelegate, NSLayoutManagerDelegate {
    weak var model: SecretNoteModel?
    /// Secrets clicked open while the rest stay concealed.
    private var revealed: Set<ObjectIdentifier> = []

    static let bodyFont = NSFont.systemFont(ofSize: 14)
    static let secretFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private var bodyAttributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 7
        return [.font: Self.bodyFont, .foregroundColor: MenuPalette.editorText, .paragraphStyle: style]
    }

    func load(text: String, spans: [NoteSecrets.Span]) {
        let content = NSMutableAttributedString(string: text, attributes: bodyAttributes)
        for span in spans where span.range.location + span.range.length <= content.length {
            content.addAttributes([.noteSecret: NoteSecretToken(key: span.key), .font: Self.secretFont], range: span.range)
        }
        textStorage?.setAttributedString(content)
        typingAttributes = bodyAttributes
    }

    var concealing: Bool { model?.conceal ?? true }

    func isHidden(_ token: NoteSecretToken) -> Bool {
        concealing && !revealed.contains(ObjectIdentifier(token))
    }

    func concealChanged() {
        revealed = []
        redrawGlyphs()
    }

    private func redrawGlyphs() {
        guard let storage = textStorage, let layoutManager else { return }
        let all = NSRange(location: 0, length: storage.length)
        layoutManager.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        needsDisplay = true
    }

    // MARK: Marking

    func toggleMark() {
        guard let storage = textStorage else { return }
        var range = selectedRange()
        guard range.length > 0 else { return }
        if allSecret(range) {
            guard shouldChangeText(in: range, replacementString: nil) else { return }
            storage.removeAttribute(.noteSecret, range: range)
            storage.addAttribute(.font, value: Self.bodyFont, range: range)
            didChangeText()
        } else {
            // Leading and trailing spaces and line breaks stay outside the chip.
            let text = storage.string as NSString
            let trim = CharacterSet.whitespacesAndNewlines
            while range.length > 0, let scalar = UnicodeScalar(text.character(at: range.location)), trim.contains(scalar) {
                range.location += 1
                range.length -= 1
            }
            while range.length > 0, let scalar = UnicodeScalar(text.character(at: range.location + range.length - 1)), trim.contains(scalar) {
                range.length -= 1
            }
            guard range.length > 0, shouldChangeText(in: range, replacementString: nil) else { return }
            // A secret marked over part of another keeps that one's field.
            var key: String?
            storage.enumerateAttribute(.noteSecret, in: range) { value, _, stop in
                if let token = value as? NoteSecretToken, let existing = token.key {
                    key = existing
                    stop.pointee = true
                }
            }
            let token = NoteSecretToken(key: key)
            storage.addAttributes([.noteSecret: token, .font: Self.secretFont], range: range)
            revealed.insert(ObjectIdentifier(token))
            didChangeText()
        }
        selectionMoved()
        redrawGlyphs()
    }

    private func allSecret(_ range: NSRange) -> Bool {
        guard let storage = textStorage, range.length > 0 else { return false }
        var all = true
        storage.enumerateAttribute(.noteSecret, in: range) { value, _, stop in
            if value == nil {
                all = false
                stop.pointee = true
            }
        }
        return all
    }

    private func token(at index: Int) -> NoteSecretToken? {
        guard let storage = textStorage, index >= 0, index < storage.length else { return nil }
        return storage.attribute(.noteSecret, at: index, effectiveRange: nil) as? NoteSecretToken
    }

    // MARK: Typing and clicking

    /// Text typed right after a chip is not part of it; text typed inside one is.
    private func selectionMoved() {
        let range = selectedRange()
        let inside = range.length == 0 && token(at: range.location - 1) != nil && token(at: range.location - 1) === token(at: range.location)
        var attributes = bodyAttributes
        if inside, let token = token(at: range.location) {
            attributes[.noteSecret] = token
            attributes[.font] = Self.secretFont
        }
        typingAttributes = attributes
        model?.selectionChanged(hasSelection: range.length > 0, isSecret: allSecret(range))
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        selectionMoved()
    }

    func textDidChange(_ notification: Notification) {
        guard let storage = textStorage else { return }
        let (text, spans) = SecretNoteModel.spans(of: storage)
        model?.text = text
        model?.spans = spans
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { model?.focused = true }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { model?.focused = false }
        return resigned
    }

    /// A click on a concealed secret shows it, and puts the caret there as usual.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        if concealing, let token = token(at: index) ?? token(at: index - 1), isHidden(token) {
            revealed.insert(ObjectIdentifier(token))
            redrawGlyphs()
        }
        super.mouseDown(with: event)
    }

    // MARK: Dots in place of a concealed secret's letters

    private static var bulletGlyphs: [String: CGGlyph] = [:]

    private static func bullet(in font: NSFont) -> CGGlyph {
        if let glyph = bulletGlyphs[font.fontName] { return glyph }
        var characters: [UniChar] = [0x2022]
        var glyphs: [CGGlyph] = [0]
        CTFontGetGlyphsForCharacters(font as CTFont, &characters, &glyphs, 1)
        bulletGlyphs[font.fontName] = glyphs[0]
        return glyphs[0]
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>,
        font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard concealing, let storage = layoutManager.textStorage else { return 0 }
        var replaced: [CGGlyph]?
        for index in 0..<glyphRange.length {
            guard !properties[index].contains(.controlCharacter),
                  let token = storage.attribute(.noteSecret, at: characterIndexes[index], effectiveRange: nil) as? NoteSecretToken,
                  isHidden(token) else { continue }
            if replaced == nil { replaced = Array(UnsafeBufferPointer(start: glyphs, count: glyphRange.length)) }
            replaced?[index] = Self.bullet(in: font)
        }
        guard let replaced else { return 0 }
        layoutManager.setGlyphs(replaced, properties: properties, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        return glyphRange.length
    }
}

/// Draws each secret's chip under its text: orange while shown, grey while concealed.
final class SecretNoteLayoutManager: NSLayoutManager {
    weak var owner: SecretNoteTextView?

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(.noteSecret, in: characters) { value, range, _ in
            guard let token = value as? NoteSecretToken else { return }
            let hidden = owner?.isHidden(token) ?? true
            let fill = hidden ? MenuPalette.ink(0.08) : NSColor.palette(light: 0xEE8C32, dark: 0xEE8C32, alpha: hidden ? 0.08 : 0.16)
            fill.setFill()
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                // The line fragment includes the paragraph's extra spacing below; the chip covers the letters only.
                var chip = rect.offsetBy(dx: origin.x, dy: origin.y)
                chip.size.height = min(chip.height, 19)
                chip = chip.insetBy(dx: -4, dy: 0)
                NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4).fill()
            }
        }
    }
}
