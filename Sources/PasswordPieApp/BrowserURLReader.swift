import ApplicationServices
import Foundation
import PasswordPieCore

/// Reads the front tab's address from a browser window with the Accessibility API, for when its extension is not
/// connected. Used only to list the site's accounts; it never asks for Accessibility and never logs what it read.
/// Every attribute read is a blocking call into the browser, so the walk is bounded by a node budget and a deadline
/// and must run off the main thread.
enum BrowserURLReader {
    static let messagingTimeout: Float = 0.25
    static let nodeBudget = 300
    static let deadline: TimeInterval = 0.3

    /// The `AXURL` of the focused window's web area, or for Chrome the address field's text. Nil without Accessibility.
    static func read(pid: pid_t, browser: BridgeBrowser) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let window: AXUIElement = attribute(app, kAXFocusedWindowAttribute) else { return nil }
        let end = Date().addingTimeInterval(deadline)
        var queue: [AXUIElement] = [window]
        var visited = 0
        var address: String?
        while !queue.isEmpty, visited < nodeBudget, Date() < end {
            let element = queue.removeFirst()
            visited += 1
            let role: String? = attribute(element, kAXRoleAttribute)
            if role == "AXWebArea" {
                if let url: URL = attribute(element, "AXURL"), BrowserSite(url: url.absoluteString) != nil {
                    return url.absoluteString
                }
                // A page's own tree is large and holds no address; do not walk into it.
                continue
            }
            if browser == .chrome, address == nil, role == (kAXTextFieldRole as String),
               let value: String = attribute(element, kAXValueAttribute) {
                address = addressFieldURL(value)
            }
            if let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) {
                queue += children
            }
        }
        return address
    }

    // MARK: The field that has the caret

    /// What Accessibility says of the element that has the keyboard in a browser.
    struct FocusedElement: Equatable {
        var role: String?
        var subrole: String?
        /// The address (`AXURL`) of each web area above it, nearest first. None for the browser's own controls, such
        /// as the address bar; more than one for a field in a frame inside the page.
        var webAreas: [String?]
        /// The page shows a password field: this element, or another in the same web area.
        var passwordFieldOnPage: Bool
    }

    /// The address of the page whose sign-in form has the caret, or nil: the caret must be in a text field of the page
    /// itself (not the address bar or another control of the browser, and not a frame inside the page, which may be
    /// another site's), that field must not be the password field, and the page must show one. Typing a username, a
    /// Tab and a password there is what ⇧Return does; without all of this, the keystrokes could land in the address
    /// bar, on the page's keyboard shortcuts, or in a field that has nothing to do with signing in. With the caret in
    /// the password field, the username would go into it and the password into whatever comes after it.
    static func signInPageURL(of focused: FocusedElement) -> String? {
        guard focused.role == (kAXTextFieldRole as String), focused.subrole != (kAXSecureTextFieldSubrole as String),
              focused.passwordFieldOnPage,
              focused.webAreas.count == 1, let url = focused.webAreas[0], BrowserSite(url: url) != nil else { return nil }
        return url
    }

    /// `signInPageURL` of the element that has the keyboard in the browser `pid`. Nil without Accessibility, and for a
    /// browser that does not say which element that is. Bounded like `read`, and for off the main thread.
    static func signInPage(pid: pid_t) -> String? {
        focusedElement(pid: pid).flatMap(signInPageURL(of:))
    }

    static let parentBudget = 64

    static func focusedElement(pid: pid_t) -> FocusedElement? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let element: AXUIElement = attribute(app, kAXFocusedUIElementAttribute) else { return nil }
        let end = Date().addingTimeInterval(deadline)
        let role: String? = attribute(element, kAXRoleAttribute)
        let subrole: String? = attribute(element, kAXSubroleAttribute)
        var areas: [(element: AXUIElement, url: String?)] = []
        var current = element
        var climbed = 0
        while climbed < parentBudget, Date() < end, let parent: AXUIElement = attribute(current, kAXParentAttribute) {
            climbed += 1
            let parentRole: String? = attribute(parent, kAXRoleAttribute)
            if parentRole == "AXWebArea" {
                let url: URL? = attribute(parent, "AXURL")
                areas.append((parent, url?.absoluteString))
            }
            current = parent
        }
        // The caret in the password field itself is no place to start typing a username (`signInPageURL`): nothing
        // more to look for then.
        var password = subrole == (kAXSecureTextFieldSubrole as String)
        if !password, areas.count == 1 { password = showsPasswordField(areas[0].element, until: end) }
        return FocusedElement(role: role, subrole: subrole, webAreas: areas.map(\.url), passwordFieldOnPage: password)
    }

    /// Looks through one page for a password field, within the node budget and the deadline. Frames inside it are
    /// other documents and are not looked into.
    private static func showsPasswordField(_ webArea: AXUIElement, until end: Date) -> Bool {
        var queue: [AXUIElement] = attribute(webArea, kAXChildrenAttribute) ?? []
        var visited = 0
        while !queue.isEmpty, visited < nodeBudget, Date() < end {
            let element = queue.removeFirst()
            visited += 1
            let subrole: String? = attribute(element, kAXSubroleAttribute)
            if subrole == (kAXSecureTextFieldSubrole as String) { return true }
            let role: String? = attribute(element, kAXRoleAttribute)
            if role == "AXWebArea" { continue }
            if let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) { queue += children }
        }
        return false
    }

    /// Chrome's address field shows `github.com/login` without the scheme. Text that is not an address gives nil.
    static func addressFieldURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let site = BrowserSite(url: candidate), site.host.contains(".") || site.host == "localhost" else { return nil }
        return candidate
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! T)
        }
        if T.self == [AXUIElement].self {
            return value as? [AXUIElement] as? T
        }
        return value as? T
    }
}
