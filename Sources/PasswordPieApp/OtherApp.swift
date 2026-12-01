import AppKit
import PasswordPieCore

/// PasswordPie and PasswordPie Dev (the app `make install` builds) are two apps to macOS, and they share the socket the
/// browser extensions use, the agents' socket, the keyboard shortcut, the `passwordpie://` link and Chrome's host
/// manifests. So only one of them runs at a time: the one started second asks before it opens or writes any of those,
/// and either takes over from the other or quits. See docs/CHANNELS.md, "Your own build".
enum OtherApp {
    struct Question: Equatable {
        let title: String
        let detail: String
        let quitOther: String
        let cancel: String
    }

    /// What the app started second asks. `own` and `other` are the two apps' names.
    static func question(own: String = AppNamespace.appName, other: String = AppNamespace.otherName) -> Question {
        Question(
            title: "\(other) is running",
            detail: "\(own) and \(other) share the keyboard shortcut and the connection to your browsers, so only one of them runs at a time. Quit \(other) to use \(own).",
            quitOther: "Quit \(other)",
            cancel: "Cancel"
        )
    }

    /// The other app's running copies. Looked up by bundle ID: the two never have the same one.
    static func running(bundleID: String = AppNamespace.otherID) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    }

    /// How long the other app gets to quit after it was asked to.
    static let quitSeconds: TimeInterval = 5

    /// Returns when the other app is not running. When it is, asks; unless the person has it quit and it does, this app
    /// exits here, having opened no socket, registered no shortcut and written no host manifest.
    @MainActor
    static func makeWayOrExit() {
        let others = running()
        guard !others.isEmpty else { return }
        let question = question()
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.detail
        alert.addButton(withTitle: question.quitOther)
        alert.addButton(withTitle: question.cancel)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { exit(0) }
        others.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(quitSeconds)
        // `isTerminated` changes on this run loop.
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        guard others.allSatisfy(\.isTerminated) else {
            NSLog("PasswordPie: %@ did not quit", AppNamespace.otherName)
            exit(0)
        }
    }
}
