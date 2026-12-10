import AppKit
import ApplicationServices
import Foundation
import PasswordPieCore

/// The app the panel opened over, when its keyboard focus was in a password box then. See "Return types into an app's
/// password box" in docs/UX.md.
struct PasswordFieldTarget: Equatable {
    var app: LinkedApp
    var pid: pid_t
}

/// Whether the element that has the keyboard in an app is a password box (a secure text field). Reads which element
/// that is and its subrole, nothing else: never a value, never anything on screen. It never asks for Accessibility. Every
/// read is a blocking call into the other app, bounded by `BrowserURLReader.messagingTimeout`, so it runs off the main
/// thread.
enum FocusedField {
    /// True for a password box, false for any other element, nil when the app does not say (no Accessibility, no
    /// focused element, no answer in time).
    static func isPasswordField(pid: pid_t, trusted: Bool = AXIsProcessTrusted()) -> Bool? {
        guard trusted else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, BrowserURLReader.messagingTimeout)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, BrowserURLReader.messagingTimeout)
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success else { return false }
        return (subrole as? String) == (kAXSecureTextFieldSubrole as String)
    }

    /// The check right before Return types: `target`'s app is still the one in front, its caret is still in a
    /// password box, and PasswordPie's panel is not open again (it would have the keys). Answers on the main actor.
    @MainActor
    static func check(
        _ target: PasswordFieldTarget,
        panelVisible: @escaping @MainActor () -> Bool,
        frontmost: @escaping @MainActor () -> (pid: pid_t, bundleID: String?)? = {
            NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.bundleIdentifier) }
        },
        read: @escaping @Sendable (pid_t) -> Bool? = { isPasswordField(pid: $0) },
        answer: @escaping @MainActor (Bool) -> Void
    ) {
        let pid = target.pid
        DispatchQueue.global(qos: .userInitiated).async {
            let inPasswordField = read(pid) == true
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Asked last, closest to the typing. The identifier too: a process id can be reused.
                    let front = frontmost()
                    let sameApp = front?.pid == pid && front?.bundleID == target.app.bundleID
                    answer(inPasswordField && sameApp && !panelVisible())
                }
            }
        }
    }
}

/// Where the caret was in the app the panel opened over, read once as it opens: Return goes by this, so that without a
/// password box it does exactly what it did before, with no wait. Over a browser, or without Accessibility, nothing
/// is read.
@MainActor
final class PasswordFieldSnapshot {
    /// The app's password box had the caret as the panel opened. Nil until the read answers yes, and once it closes.
    private(set) var target: PasswordFieldTarget?
    private var generation = 0

    // Replaced in tests, which never read Accessibility.
    var isTrusted: () -> Bool = { AXIsProcessTrusted() }
    var read: @Sendable (pid_t) -> Bool? = { FocusedField.isPasswordField(pid: $0) }
    var background: (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.global(qos: .userInitiated).async(execute: $0) }

    init() {
        #if DEBUG
        // A test that opens a real panel must not read the app in front of the person at this Mac.
        if NSClassFromString("XCTestCase") != nil { isTrusted = { false } }
        #endif
    }

    /// `app` is the app the panel opens over when an account can be linked to it (not a browser, and really in front);
    /// nil otherwise. Called before the panel takes the keyboard.
    func panelOpening(over app: LinkedApp?, pid: pid_t?) {
        generation += 1
        target = nil
        guard let app, let pid, isTrusted() else { return }
        let opening = generation
        let read = read
        background { [weak self] in
            let inPasswordField = read(pid) == true
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == opening, inPasswordField else { return }
                    self.target = PasswordFieldTarget(app: app, pid: pid)
                }
            }
        }
    }

    func panelClosed() {
        generation += 1
        target = nil
    }
}
