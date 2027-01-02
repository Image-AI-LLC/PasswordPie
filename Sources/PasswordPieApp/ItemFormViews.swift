import AppKit
import PasswordPieCore
import SwiftUI

// MARK: The stacked form of a card, an identity, a note or a password (DESIGN.md, "Item editor")

enum FormMetrics {
    /// The editor's content width: 450 less 20 on each side.
    static let width: CGFloat = 410
    /// Between fields that sit side by side, and between one field and the next label.
    static let gap: CGFloat = 12
    static let field: CGFloat = 30
    static let radius: CGFloat = 6
}

/// The kinds' short names on the strip: "Card", "Note".
func kindStripName(_ kind: ItemCategory) -> String {
    switch kind {
    case .creditCard: return "Card"
    case .secureNote: return "Note"
    default: return kind.singularName
    }
}

/// A white field's fill, edge and focus outline.
struct FormBox: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var focused: Bool
    var invalid: Bool = false
    var height: CGFloat? = FormMetrics.field

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let stroke: Color = invalid
            ? Palette.error(dark: dark)
            : focused ? Palette.focus(dark: dark) : Palette.text(dark: dark).opacity(dark ? 0.2 : 0.16)
        content
            .frame(height: height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: FormMetrics.radius).fill(Palette.fieldSurface(dark: dark)))
            .overlay(
                RoundedRectangle(cornerRadius: FormMetrics.radius)
                    .strokeBorder(stroke, lineWidth: (invalid || focused) ? 1.5 : 0.8)
            )
    }
}

/// The small lowercase name over a field.
struct FormLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    var text: String
    var invalid: Bool = false

    var body: some View {
        let dark = colorScheme == .dark
        Text(text.lowercased())
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(invalid ? Palette.error(dark: dark) : Palette.secondaryText(dark: dark))
            .lineLimit(1)
            .padding(.leading, 2)
            .accessibilityHidden(true)
    }
}

/// ADDRESS: the heading of a group of fields.
struct FormSectionLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    var text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(Color(nsColor: MenuPalette.tertiaryText))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A label above a one-line white field, with what sits inside it at the end: an eye, the card's network.
struct FormTextField<Trailing: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var label: String
    var placeholder = ""
    @Binding var text: String
    var secure = false
    var mono = false
    var takesKeyboard = false
    var invalid = false
    @ViewBuilder var trailing: Trailing
    @FocusState private var focused: Bool

    var body: some View {
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 5) {
            FormLabel(text: label, invalid: invalid)
            HStack(spacing: 6) {
                Group {
                    if secure {
                        SecureField(placeholder, text: $text)
                    } else {
                        TextField(placeholder, text: $text)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: mono ? .monospaced : .default))
                .foregroundStyle(Palette.text(dark: dark))
                .focused($focused)
                .accessibilityLabel(label)
                trailing
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .modifier(FormBox(focused: focused, invalid: invalid))
        }
        .onAppear { if takesKeyboard { focused = true } }
    }
}

extension FormTextField where Trailing == EmptyView {
    init(label: String, placeholder: String = "", text: Binding<String>, secure: Bool = false, mono: Bool = false, takesKeyboard: Bool = false, invalid: Bool = false) {
        self.init(label: label, placeholder: placeholder, text: text, secure: secure, mono: mono, takesKeyboard: takesKeyboard, invalid: invalid) { EmptyView() }
    }
}

/// A label above a white text area of several lines: notes, a whole address.
struct FormTextArea: View {
    @Environment(\.colorScheme) private var colorScheme
    var label: String
    @Binding var text: String
    var height: CGFloat = 50
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            FormLabel(text: label)
            TextEditor(text: $text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(.horizontal, 5)
                .padding(.vertical, 6)
                .modifier(FormBox(focused: focused, height: height))
                .accessibilityLabel(label)
        }
    }
}

/// The eye inside a hidden field.
struct FormEyeButton: View {
    @Environment(\.colorScheme) private var colorScheme
    var shown: Bool
    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: shown ? "eye.slash" : "eye")
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: MenuPalette.tertiaryText))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shown ? "Hide \(label)" : "Show \(label)")
        .accessibilityLabel(shown ? "Hide \(label)" : "Show \(label)")
    }
}

/// VISA in a thin box, inside the card number's field once the number says which network it is.
struct CardNetworkBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    var network: CardNetwork

    var body: some View {
        let dark = colorScheme == .dark
        Text(network.name.uppercased())
            .font(.system(size: 8.5, weight: .heavy).italic())
            .tracking(0.4)
            .foregroundStyle(dark ? Palette.secondaryText(dark: true) : Color(hex: 0x4A3F35))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(minWidth: 34, minHeight: 15)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.text(dark: dark).opacity(0.3), lineWidth: 0.8))
            .fixedSize()
            .accessibilityLabel(network.name)
    }
}

/// New Item's kinds, full width, each as wide as its name needs. DESIGN.md, "Item editor".
struct KindStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    var selection: ItemCategory
    var choose: (ItemCategory) -> Void

    var body: some View {
        let dark = colorScheme == .dark
        // Wallets have their own secure editor. A generic draft cannot be turned into one.
        let kinds = ItemTemplate.creatable.filter { $0 != .cryptoWallet }
        let widths = kinds.map { CGFloat(kindStripName($0).count) * 6.6 + 30 }
        let scale = FormMetrics.width / widths.reduce(0, +)
        HStack(spacing: 0) {
            ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                let selected = kind == selection
                Button { choose(kind) } label: {
                    Text(kindStripName(kind))
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Palette.text(dark: dark) : Palette.secondaryText(dark: dark))
                        .frame(width: widths[index] * scale - 4, height: 24)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 5.5)
                                    .fill(Palette.fieldSurface(dark: dark))
                                    .overlay(RoundedRectangle(cornerRadius: 5.5).strokeBorder(Palette.text(dark: dark).opacity(0.16), lineWidth: 0.5))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: widths[index] * scale)
                .accessibilityLabel(kind.singularName)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(width: FormMetrics.width, height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.text(dark: dark).opacity(dark ? 0.12 : 0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Kind of item")
    }
}

/// The type tile and the title in a white field, 18 pt semibold.
struct FormTitleRow: View {
    @Environment(\.colorScheme) private var colorScheme
    var kind: ItemCategory
    @Binding var title: String
    var placeholder: String
    var invalid = false
    @FocusState private var focused: Bool

    var body: some View {
        let dark = colorScheme == .dark
        HStack(spacing: 12) {
            TypeTileView(kind: kind, title: title, side: 34)
            TextField(placeholder, text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.text(dark: dark))
                .focused($focused)
                .padding(.horizontal, 12)
                .modifier(FormBox(focused: focused, invalid: invalid, height: 36))
                .accessibilityLabel("Title")
        }
    }
}

/// "+ Add Field" and the like, under the last field.
struct FormAddButton: View {
    @Environment(\.colorScheme) private var colorScheme
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 12, weight: .regular))
                Text(title).font(.system(size: 13))
            }
            .foregroundStyle(Palette.secondaryText(dark: colorScheme == .dark))
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Cancel: white, quiet, 76 by 28.
struct FormQuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(Palette.text(dark: dark))
            .padding(.horizontal, 12)
            .frame(minWidth: 76, minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(dark ? Palette.fieldSurface(dark: true) : Color(hex: 0xFFFDF8)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.text(dark: dark).opacity(0.16), lineWidth: 0.6))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

/// Save: orange with dark text, 76 by 28.
struct FormPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.onAccent)
            .frame(minWidth: 76, minHeight: 28)
            .padding(.horizontal, 4)
            .background(Palette.brandAccent.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 6))
            .opacity(enabled ? 1 : 0.45)
    }
}

private struct SaveTooltipShape: Shape {
    var cornerRadius: CGFloat = 8
    var arrowWidth: CGFloat = 12
    var arrowHeight: CGFloat = 6
    var arrowTrailing: CGFloat = 38

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width / 2, max(0, (rect.height - arrowHeight) / 2))
        let bodyBottom = max(r * 2, rect.height - arrowHeight)
        let minArrowX = r + arrowWidth / 2
        let maxArrowX = max(minArrowX, rect.width - r - arrowWidth / 2)
        let arrowX = min(max(rect.width - arrowTrailing, minArrowX), maxArrowX)

        var path = Path()
        path.move(to: CGPoint(x: r, y: 0))
        path.addLine(to: CGPoint(x: rect.width - r, y: 0))
        path.addArc(center: CGPoint(x: rect.width - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: rect.width, y: bodyBottom - r))
        path.addArc(center: CGPoint(x: rect.width - r, y: bodyBottom - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: arrowX + arrowWidth / 2, y: bodyBottom))
        path.addLine(to: CGPoint(x: arrowX, y: rect.height))
        path.addLine(to: CGPoint(x: arrowX - arrowWidth / 2, y: bodyBottom))
        path.addLine(to: CGPoint(x: r, y: bodyBottom))
        path.addArc(center: CGPoint(x: r, y: bodyBottom - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

func formValidationTooltipText(title: String = "Complete before saving", messages: [String]) -> String? {
    guard !messages.isEmpty else { return nil }
    return "\(title):\n" + messages.map { "• \($0)" }.joined(separator: "\n")
}

/// Floating tooltip anchored above a form's Save button listing missing or invalid fields.
struct FormValidationTooltip: View {
    @Environment(\.colorScheme) private var colorScheme
    var title: String = "Complete before saving"
    var messages: [String]

    var body: some View {
        let dark = colorScheme == .dark
        let surface = dark ? Color(hex: 0x3D352E) : Color(hex: 0xFFFDF8)
        let border = Palette.error(dark: dark).opacity(dark ? 0.55 : 0.35)
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.error(dark: dark))
            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                        .foregroundStyle(Palette.error(dark: dark))
                    Text(message)
                        .foregroundStyle(Palette.text(dark: dark))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11.5))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 15)
        .frame(maxWidth: 300, alignment: .leading)
        .background(
            SaveTooltipShape()
                .fill(surface)
                .shadow(color: .black.opacity(dark ? 0.45 : 0.16), radius: 10, y: 4)
        )
        .overlay(SaveTooltipShape().stroke(border, lineWidth: 1))
    }
}

/// Lays a line's fields side by side, each as wide as its weight says.
func formWidths(_ weights: [Double], total: CGFloat = FormMetrics.width) -> [CGFloat] {
    let room = total - FormMetrics.gap * CGFloat(max(weights.count - 1, 0))
    let sum = weights.reduce(0, +)
    return weights.map { room * CGFloat($0 / (sum > 0 ? sum : 1)) }
}

/// A field of the item's own: its name over its value, the eye of a hidden one, and a button that removes it.
struct FormCustomField: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var field: EditableField
    var takesKeyboard = false
    var remove: () -> Void
    @State private var shown = false
    @FocusState private var focus: Part?

    private enum Part { case name, value }

    var body: some View {
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                TextField("name", text: $field.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.secondaryText(dark: dark))
                    .focused($focus, equals: .name)
                    .padding(.leading, 2)
                    .accessibilityLabel("Field name")
                Button(action: remove) {
                    Image(systemName: "minus.circle").font(.system(size: 11)).foregroundStyle(Color(nsColor: MenuPalette.tertiaryText))
                }
                .buttonStyle(.plain)
                .help("Remove \(field.name)")
                .accessibilityLabel("Remove \(field.name.isEmpty ? "field" : field.name)")
            }
            HStack(spacing: 6) {
                Group {
                    if field.protected && !shown {
                        SecureField("", text: $field.value)
                    } else {
                        TextField("", text: $field.value)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: field.protected ? .monospaced : .default))
                .foregroundStyle(Palette.text(dark: dark))
                .focused($focus, equals: .value)
                .accessibilityLabel(field.name.isEmpty ? "Field value" : field.name)
                if field.protected {
                    FormEyeButton(shown: shown, label: field.name) { shown.toggle() }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .modifier(FormBox(focused: focus == .value))
        }
        .onAppear { if takesKeyboard { focus = .name } }
    }
}
