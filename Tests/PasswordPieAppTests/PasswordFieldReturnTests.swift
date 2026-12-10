import AppKit
@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// Return over an app whose caret is in its password box types the password there. See "Return types into an app's
/// password box" in docs/UX.md. Nothing here reads Accessibility, types, opens a page or writes the real clipboard.
@MainActor
final class PasswordFieldReturnTests: XCTestCase {
    private var directory: URL!
    private var window: NSWindow!
    private var session: VaultSession!
    private var pasteboard: FakePasteboard!
    private let harbor = LinkedApp(bundleID: "example.harbor", teamID: "TEAM123456", name: "Harbor")
    private let ledger = LinkedApp(bundleID: "example.ledger", teamID: nil, name: "Ledger")
    private var typed: [[FillKeystroke]] = []
    private var pages: [URL] = []
    private var pauses: [TimeInterval] = []
    private var events: [String] = []
    private var notices: [AppLinkNotice] = []
    /// What the check right before typing answers.
    private var stillInPasswordField = true
    private var checked: [PasswordFieldTarget] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("passwordfield-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("test.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
    }

    override func tearDownWithError() throws {
        window?.close()
        window = nil
        session = nil
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        try? FileManager.default.removeItem(at: directory)
    }

    private var harborField: PasswordFieldTarget { PasswordFieldTarget(app: harbor, pid: 4242) }

    /// An unlocked database with one login ("Northwind SSO") and one password item ("Wi-Fi"), and a session that records
    /// what it would type, open, copy and check.
    @discardableResult
    private func makeSession(linked: Bool, password: String = "secret") throws -> UUID {
        pasteboard = FakePasteboard()
        let session = VaultSession(pasteboard: pasteboard, writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        var entry = VaultEntry(groupPath: ["Work"])
        entry.title = "Northwind SSO"
        entry.username = "ada@northwind.example"
        entry.password = password
        entry.url = "https://sso.northwind.example"
        if linked { AppLinks.link(harbor, to: &entry) }
        session.saveEditing(entry)
        var item = VaultEntry(groupPath: ["Work"])
        item.title = "Wi-Fi"
        item.password = "wifi-secret"
        session.saveEditing(item)
        session.canTypeKeystrokes = { true }
        session.typeKeystrokes = { [unowned self] in
            typed.append($0)
            events.append("type")
        }
        session.openWebPage = { [unowned self] in
            pages.append($0)
            events.append("open")
        }
        session.afterFillPause = { [unowned self] seconds, work in
            pauses.append(seconds)
            events.append("pause \(seconds)")
            work()
        }
        session.hidePanel = { [unowned self] in events.append("hide") }
        session.passwordFieldCheck = { [unowned self] target, answer in
            checked.append(target)
            events.append("check")
            answer(stillInPasswordField)
        }
        // Once the panel is closed, the app a copy is for is whatever is in front then: here, another app.
        session.copyTargetApp = { [unowned self] in ledger }
        session.onAppLink = { [unowned self] in notices.append($0) }
        self.session = session
        return try XCTUnwrap(session.allEntries.first { $0.title == "Northwind SSO" }).id
    }

    private func id(_ title: String) throws -> UUID {
        try XCTUnwrap(session.allEntries.first { $0.title == title }).id
    }

    private func used(_ id: UUID) -> Bool { session.lastUsedMap[id] != nil }

    // MARK: The session

    func testALinkedAccountTypesOnlyItsPasswordAndCopiesNothing() throws {
        let id = try makeSession(linked: true)
        var usual = 0
        session.typePassword(id, into: harborField) { usual += 1 }
        XCTAssertEqual(typed, [[.text("secret")]], "no username, no Tab, no Return")
        XCTAssertEqual(pasteboard.writes, [])
        XCTAssertEqual(pages, [])
        XCTAssertEqual(usual, 0)
        XCTAssertTrue(used(id))
        XCTAssertEqual(notices, [], "already linked: nothing to say")
    }

    func testTheOrderIsCloseThenPauseThenCheckThenType() throws {
        let id = try makeSession(linked: true)
        var usedWhenTyped: [Bool] = []
        session.typeKeystrokes = { [unowned self] _ in
            usedWhenTyped.append(used(id))
            events.append("type")
        }
        session.typePassword(id, into: harborField) {}
        XCTAssertEqual(events, ["hide", "pause \(VaultSession.focusPause)", "check", "type"])
        XCTAssertEqual(usedWhenTyped, [false], "nothing, not even writing the usage file, between the check and the keys")
        XCTAssertTrue(used(id))
        XCTAssertEqual(checked, [harborField], "the check is for the app the panel opened over")
    }

    func testAnUnlinkedAccountIsLinkedToTheAppThePanelWasOver() throws {
        let id = try makeSession(linked: false)
        session.typePassword(id, into: harborField) {}
        XCTAssertEqual(typed, [[.text("secret")]])
        let entry = try XCTUnwrap(session.entry(id))
        XCTAssertEqual(AppLinks.apps(of: entry), [harbor], "not the app in front once the panel closed (Ledger)")
        XCTAssertEqual(notices, [.linked(entry: id, title: "Northwind SSO", app: harbor)])
        XCTAssertEqual(pasteboard.writes, [])
        XCTAssertEqual(pages, [])
    }

    func testAnAppTakenOffTheAccountBeforeStaysSilent() throws {
        let id = try makeSession(linked: true)
        session.unlinkApp(harbor, from: id)
        notices = []
        session.typePassword(id, into: harborField) {}
        XCTAssertEqual(typed, [[.text("secret")]], "the password still goes in")
        XCTAssertEqual(AppLinks.apps(of: try XCTUnwrap(session.entry(id))), [])
        XCTAssertEqual(notices, [])
    }

    func testAnAppExcludedFromAutomaticAddingStaysSilent() throws {
        let id = try makeSession(linked: false)
        session.excludeAppFromAutoLink(harbor)
        session.typePassword(id, into: harborField) {}
        XCTAssertEqual(typed, [[.text("secret")]])
        XCTAssertEqual(AppLinks.apps(of: try XCTUnwrap(session.entry(id))), [])
        XCTAssertEqual(notices, [])
    }

    func testWhenTheCaretMovedBeforeTypingNothingIsTypedAndReturnDoesWhatItDidBefore() throws {
        let id = try makeSession(linked: false)
        stillInPasswordField = false
        var usual: [String] = []
        session.typePassword(id, into: harborField) { usual.append("usual after \(self.events)") }
        XCTAssertEqual(typed, [])
        XCTAssertEqual(usual, ["usual after [\"hide\", \"pause \(VaultSession.focusPause)\", \"check\"]"])
        XCTAssertFalse(used(id), "the usual action counts its own use")
        XCTAssertEqual(AppLinks.apps(of: try XCTUnwrap(session.entry(id))), [], "nothing typed, nothing linked")
        XCTAssertEqual(notices, [])
    }

    func testWithoutAccessibilityReturnDoesWhatItDidBeforeAndAsksNothing() throws {
        let id = try makeSession(linked: true)
        session.canTypeKeystrokes = { false }
        var usual = 0
        session.typePassword(id, into: harborField) { usual += 1 }
        XCTAssertEqual(usual, 1)
        XCTAssertEqual(events, [], "no hide, no pause, no check: the usual action runs at once")
    }

    func testWithNoCheckWiredReturnDoesWhatItDidBefore() throws {
        let id = try makeSession(linked: true)
        session.passwordFieldCheck = nil
        var usual = 0
        session.typePassword(id, into: harborField) { usual += 1 }
        XCTAssertEqual(usual, 1)
        XCTAssertEqual(events, [])
    }

    func testAnAccountWithNoPasswordDoesWhatItDidBefore() throws {
        let id = try makeSession(linked: true, password: "")
        var usual = 0
        session.typePassword(id, into: harborField) { usual += 1 }
        XCTAssertEqual(usual, 1)
        XCTAssertEqual(events, [])
    }

    // MARK: The menu

    private final class Host: MenuHost {
        let rootWindow: NSWindow
        var menuLinkableApp: LinkedApp?
        var menuPasswordField: PasswordFieldTarget?
        var copied: [UUID] = []
        var onCopy: () -> Void = {}
        /// True while what Return did before runs as if the menu were still over its app.
        var holding = false
        var copiedWhileHolding: [Bool] = []
        init(window: NSWindow) { rootWindow = window }
        func menuKeepingTarget() -> (() -> Void) -> Void {
            { [unowned self] body in
                holding = true
                body()
                holding = false
            }
        }
        func menuRootNeedsLayout(contentWidth: CGFloat, contentHeight: CGFloat) {}
        func menuHide() {}
        func menuPerform(_ action: MenuAction) {}
        func menuCopyPrimary(of id: UUID) {
            copied.append(id)
            copiedWhileHolding.append(holding)
            onCopy()
        }
    }

    private var menu: MenuController!
    private var host: Host!

    /// A menu with the item titled `title` as its first, selected row.
    private func makeMenu(front: LinkedApp?, field: PasswordFieldTarget?, title: String = "Northwind SSO") {
        window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = Host(window: window)
        host.menuLinkableApp = front
        host.menuPasswordField = field
        host.onCopy = { [unowned self] in events.append("copy") }
        let menu = MenuController(session: session)
        menu.host = host
        menu.root.scroll.frame = window.contentView!.bounds
        window.contentView!.addSubview(menu.root.scroll)
        window.orderFront(nil)
        let entries = session.allEntries.filter { $0.title == title }
        menu.siteSection = { [unowned self] in
            MenuBuilder.appRows(app: front ?? harbor, entries: entries, sources: session.entrySources)
        }
        menu.reset()
        XCTAssertEqual(menu.root.selectedRow?.entryID, entries.first?.id)
        self.menu = menu
        self.host = host
    }

    private func pressReturn() async {
        XCTAssertTrue(menu.handle(.enter))
        // Return blinks the row for 200 ms before it acts.
        _ = await waitUntil(timeout: 2) { !self.events.isEmpty || !self.host.copied.isEmpty }
    }

    func testReturnOverAPasswordFieldTypesTheLinkedAccountsPassword() async throws {
        let id = try makeSession(linked: true)
        makeMenu(front: harbor, field: harborField)
        await pressReturn()
        XCTAssertEqual(typed, [[.text("secret")]])
        XCTAssertEqual(host.copied, [], "the username is not copied")
        XCTAssertEqual(pages, [])
        XCTAssertTrue(used(id))
    }

    func testReturnOverAPasswordFieldTypesAnUnlinkedAccountsPasswordAndLinksIt() async throws {
        let id = try makeSession(linked: false)
        makeMenu(front: harbor, field: harborField)
        await pressReturn()
        XCTAssertEqual(typed, [[.text("secret")]])
        XCTAssertEqual(pages, [], "no website opens")
        XCTAssertEqual(AppLinks.apps(of: try XCTUnwrap(session.entry(id))), [harbor])
    }

    func testWithoutAPasswordFieldALinkedAccountCopiesItsUsernameAtOnce() async throws {
        let id = try makeSession(linked: true)
        makeMenu(front: harbor, field: nil)
        await pressReturn()
        XCTAssertEqual(host.copied, [id])
        XCTAssertEqual(events, ["copy"], "no hide, pause or check before the copy")
        XCTAssertEqual(checked, [])
        XCTAssertEqual(typed, [])
    }

    func testWithoutAPasswordFieldAnUnlinkedAccountOpensItsWebsiteAsBefore() async throws {
        try makeSession(linked: false)
        makeMenu(front: harbor, field: nil)
        await pressReturn()
        XCTAssertEqual(pages, [URL(string: "https://sso.northwind.example")!])
        XCTAssertEqual(typed, [[.text("ada@northwind.example"), .tab, .text("secret")]])
        XCTAssertEqual(checked, [])
        XCTAssertEqual(pauses, [VaultSession.pageLoadPause])
    }

    func testWhenTheCheckBeforeTypingFailsALinkedAccountCopiesItsUsername() async throws {
        let id = try makeSession(linked: true)
        stillInPasswordField = false
        makeMenu(front: harbor, field: harborField)
        await pressReturn()
        _ = await waitUntil(timeout: 2) { !self.host.copied.isEmpty }
        XCTAssertEqual(typed, [])
        XCTAssertEqual(host.copied, [id])
        XCTAssertEqual(events, ["hide", "pause \(VaultSession.focusPause)", "check", "copy"])
        XCTAssertEqual(host.copiedWhileHolding, [true], "copied for the app the menu was over, not the one in front now")
    }

    func testWhenTheCheckBeforeTypingFailsAnUnlinkedAccountOpensItsWebsite() async throws {
        try makeSession(linked: false)
        stillInPasswordField = false
        var filledWhileHolding: [Bool] = []
        session.browserFill = { [unowned self] _, _, _ in
            filledWhileHolding.append(host.holding)
            return false
        }
        makeMenu(front: harbor, field: harborField)
        await pressReturn()
        XCTAssertEqual(filledWhileHolding, [true], "filled for the app the menu was over, not the one in front now")
        XCTAssertEqual(pages, [URL(string: "https://sso.northwind.example")!])
        XCTAssertEqual(typed, [[.text("ada@northwind.example"), .tab, .text("secret")]], "the usual Open and Fill")
    }

    func testOverABrowserAStalePasswordFieldIsIgnored() async throws {
        try makeSession(linked: false)
        // The menu is over a browser (no linkable app); a password field from another app must not count.
        makeMenu(front: nil, field: harborField)
        await pressReturn()
        XCTAssertEqual(checked, [])
        XCTAssertEqual(pages, [URL(string: "https://sso.northwind.example")!], "the usual Open and Fill")
    }

    func testAPasswordFieldOfAnotherAppIsIgnored() async throws {
        let id = try makeSession(linked: true)
        makeMenu(front: harbor, field: PasswordFieldTarget(app: ledger, pid: 99))
        await pressReturn()
        XCTAssertEqual(checked, [])
        XCTAssertEqual(host.copied, [id])
    }

    func testAPasswordItemTypesAsItAlwaysDid() async throws {
        try makeSession(linked: false)
        makeMenu(front: harbor, field: harborField, title: "Wi-Fi")
        await pressReturn()
        XCTAssertEqual(typed, [[.text("wifi-secret")]])
        XCTAssertEqual(checked, [], "the usual ⇧Return path, without the new check")
        XCTAssertEqual(events, ["hide", "pause \(VaultSession.focusPause)", "type"])
    }

    func testAnAccountWithNoPasswordCopiesItsUsernameAsBefore() async throws {
        let id = try makeSession(linked: true, password: "")
        makeMenu(front: harbor, field: harborField)
        await pressReturn()
        XCTAssertEqual(host.copied, [id])
        XCTAssertEqual(checked, [])
    }

    private func returnInTheDetails(on kind: DetailField.Kind) async throws {
        let id = try makeSession(linked: true)
        makeMenu(front: harbor, field: harborField)
        XCTAssertTrue(menu.handle(.right), "→ opens the details")
        let details = try XCTUnwrap(menu.openDetails)
        details.focused = try XCTUnwrap(details.fields.firstIndex { $0.kind == kind })
        XCTAssertTrue(menu.handle(.enter))
        let done = await waitUntil(timeout: 2) { !self.typed.isEmpty || !self.host.copied.isEmpty }
        XCTAssertTrue(done)
        XCTAssertEqual(typed, [[.text("secret")]], "the same as Return on the row")
        XCTAssertEqual(host.copied, [])
        XCTAssertEqual(pasteboard.writes, [])
        XCTAssertTrue(used(id))
        menu.closeAll()
    }

    func testReturnOnThePasswordInTheDetailsTypesThePassword() async throws {
        try await returnInTheDetails(on: .password)
    }

    func testReturnOnTheUsernameInTheDetailsTypesThePassword() async throws {
        try await returnInTheDetails(on: .username)
    }

    // MARK: Where the caret was as the panel opened

    private final class Reads: @unchecked Sendable {
        var pids: [pid_t] = []
        var answer: Bool? = true
    }

    private func makeSnapshot(trusted: Bool = true, reads: Reads, pending: @escaping (@escaping @Sendable () -> Void) -> Void) -> PasswordFieldSnapshot {
        let snapshot = PasswordFieldSnapshot()
        snapshot.isTrusted = { trusted }
        snapshot.read = { pid in
            reads.pids.append(pid)
            return reads.answer
        }
        snapshot.background = pending
        return snapshot
    }

    func testThePasswordFieldIsReadAsThePanelOpens() async {
        let reads = Reads()
        let snapshot = makeSnapshot(reads: reads) { $0() }
        snapshot.panelOpening(over: harbor, pid: 4242)
        let seen = await waitUntil(timeout: 2) { snapshot.target != nil }
        XCTAssertTrue(seen)
        XCTAssertEqual(snapshot.target, harborField)
        XCTAssertEqual(reads.pids, [4242])
    }

    func testAnotherFieldOrNoAnswerIsNoPasswordField() async {
        for answer in [false, nil] as [Bool?] {
            let reads = Reads()
            reads.answer = answer
            var works: [@Sendable () -> Void] = []
            let snapshot = makeSnapshot(reads: reads) { works.append($0) }
            snapshot.panelOpening(over: harbor, pid: 4242)
            works.forEach { $0() }
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertNil(snapshot.target, "\(String(describing: answer))")
            XCTAssertEqual(reads.pids, [4242])
        }
    }

    func testWithoutAccessibilityNothingIsRead() {
        let reads = Reads()
        let snapshot = makeSnapshot(trusted: false, reads: reads) { $0() }
        snapshot.panelOpening(over: harbor, pid: 4242)
        XCTAssertEqual(reads.pids, [])
        XCTAssertNil(snapshot.target)
    }

    func testOverABrowserNothingIsRead() {
        let reads = Reads()
        let snapshot = makeSnapshot(reads: reads) { $0() }
        snapshot.panelOpening(over: nil, pid: 4242)
        XCTAssertEqual(reads.pids, [])
        XCTAssertNil(snapshot.target)
    }

    func testAnAnswerThatComesAfterThePanelClosedIsDropped() async {
        let reads = Reads()
        var works: [@Sendable () -> Void] = []
        let snapshot = makeSnapshot(reads: reads) { works.append($0) }
        snapshot.panelOpening(over: harbor, pid: 4242)
        snapshot.panelClosed()
        works.forEach { $0() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(snapshot.target)
    }

    func testAnAnswerForAnEarlierOpeningIsDropped() async {
        let reads = Reads()
        var works: [@Sendable () -> Void] = []
        let snapshot = makeSnapshot(reads: reads) { works.append($0) }
        snapshot.panelOpening(over: harbor, pid: 4242)
        snapshot.panelOpening(over: ledger, pid: 99)
        reads.answer = true
        works[0]()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(snapshot.target, "the first opening's answer is about Harbor")
        works[1]()
        let seen = await waitUntil(timeout: 2) { snapshot.target != nil }
        XCTAssertTrue(seen)
        XCTAssertEqual(snapshot.target, PasswordFieldTarget(app: ledger, pid: 99))
    }

    func testClosingThePanelForgetsThePasswordField() async {
        let reads = Reads()
        let snapshot = makeSnapshot(reads: reads) { $0() }
        snapshot.panelOpening(over: harbor, pid: 4242)
        _ = await waitUntil(timeout: 2) { snapshot.target != nil }
        snapshot.panelClosed()
        XCTAssertNil(snapshot.target)
    }

    func testOpeningAgainForgetsTheLastAnswerBeforeTheNewOneComes() async {
        let reads = Reads()
        var works: [@Sendable () -> Void] = []
        let snapshot = makeSnapshot(reads: reads) { works.append($0) }
        snapshot.panelOpening(over: harbor, pid: 4242)
        works[0]()
        _ = await waitUntil(timeout: 2) { snapshot.target != nil }
        snapshot.panelOpening(over: harbor, pid: 4242)
        XCTAssertNil(snapshot.target, "until the new read answers, Return goes by what it did before")
    }

    // MARK: The panel

    func testThePanelReadsAsItOpensOverAnAppAndForgetsAsItCloses() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "the panel needs a screen to become visible")
        try makeSession(linked: true)
        let panel = PanelController(session: session)
        let reads = Reads()
        panel.passwordField.isTrusted = { true }
        panel.passwordField.read = { pid in
            reads.pids.append(pid)
            return true
        }
        panel.passwordField.background = { $0() }
        panel.show(.hotkey)
        defer { panel.hide() }
        // Whatever app is in front of this test: read once if an account can be linked to it, never otherwise.
        guard let app = panel.menuLinkableApp, let pid = panel.targetApp?.processIdentifier else {
            XCTAssertEqual(reads.pids, [], "over a browser or PasswordPie itself, nothing is read")
            return
        }
        XCTAssertEqual(reads.pids, [pid])
        let seen = await waitUntil(timeout: 2) { panel.menuPasswordField != nil }
        XCTAssertTrue(seen)
        XCTAssertEqual(panel.menuPasswordField, PasswordFieldTarget(app: app, pid: pid))
        panel.hide()
        XCTAssertNil(panel.menuPasswordField, "closing forgets it")
        XCTAssertNil(panel.passwordField.target)
    }

    func testWhatReturnDidBeforeGoesByTheAppThePanelWasOverAfterItClosed() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "the panel needs a screen to become visible")
        try makeSession(linked: true)
        let panel = PanelController(session: session)
        panel.show(.hotkey)
        let over = panel.fillTarget
        let keepingTarget = panel.menuKeepingTarget()
        panel.hide()
        // Another app comes to the front once the panel has closed.
        let other = try XCTUnwrap(["com.apple.dock", "com.apple.finder"].lazy
            .compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
            .first { $0 != over.app })
        panel.frontmostApp = { other }
        XCTAssertEqual(panel.fillTarget.app, other, "with the panel closed, a fill is for the app in front")
        var inside: (app: NSRunningApplication?, inFront: Bool)?
        keepingTarget { inside = panel.fillTarget }
        XCTAssertEqual(inside?.app, over.app)
        XCTAssertEqual(inside?.inFront, over.inFront)
        XCTAssertEqual(panel.fillTarget.app, other, "and again once what Return did before has run")
        XCTAssertEqual(panel.menuPasswordField, nil, "a closed panel has no password box to type into")
    }

    func testShowingAnOpenPanelAgainDoesNotReadAgain() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "the panel needs a screen to become visible")
        try makeSession(linked: true)
        let panel = PanelController(session: session)
        let reads = Reads()
        panel.passwordField.isTrusted = { true }
        panel.passwordField.read = { pid in
            reads.pids.append(pid)
            return true
        }
        panel.passwordField.background = { $0() }
        panel.show(.hotkey)
        defer { panel.hide() }
        let first = reads.pids.count
        panel.show(.hotkey)
        XCTAssertEqual(reads.pids.count, first, "the app no longer has the keyboard: what was read as it opened stands")
    }

    func testInATestProcessThePanelReadsNothingOfItsOwnAccord() throws {
        XCTAssertFalse(PasswordFieldSnapshot().isTrusted(), "a real panel in a test never reads the app in front")
    }

    // MARK: The check right before typing

    private func check(read: Bool?, front: pid_t?, bundleID: String? = "example.harbor", panelVisible: Bool) async -> Bool? {
        var answer: Bool?
        FocusedField.check(harborField, panelVisible: { panelVisible }, frontmost: { front.map { ($0, bundleID) } },
                           read: { _ in read }) { answer = $0 }
        _ = await waitUntil(timeout: 2) { answer != nil }
        return answer
    }

    func testTheCheckPassesOnlyWithTheSameAppInFrontAndItsCaretInAPasswordBox() async {
        let yes = await check(read: true, front: 4242, panelVisible: false)
        XCTAssertEqual(yes, true)
        let anotherApp = await check(read: true, front: 99, panelVisible: false)
        XCTAssertEqual(anotherApp, false, "another app came to the front")
        let noApp = await check(read: true, front: nil, panelVisible: false)
        XCTAssertEqual(noApp, false)
        let reusedPID = await check(read: true, front: 4242, bundleID: "example.other", panelVisible: false)
        XCTAssertEqual(reusedPID, false, "the same process id, now another app's")
        let anotherField = await check(read: false, front: 4242, panelVisible: false)
        XCTAssertEqual(anotherField, false, "the caret moved out of the password box")
        let noAnswer = await check(read: nil, front: 4242, panelVisible: false)
        XCTAssertEqual(noAnswer, false, "the app did not say")
    }

    func testTheCheckFailsWhileThePanelIsOpenAgain() async {
        let reopened = await check(read: true, front: 4242, panelVisible: true)
        XCTAssertEqual(reopened, false, "the panel's search field would get the password")
    }

    // MARK: Reading Accessibility

    func testTheFocusReaderNeverReadsAValueOrAsks() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PasswordPieApp/PasswordFieldFocus.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("kAXValueAttribute"), "never a field's value")
        XCTAssertFalse(source.contains("AXIsProcessTrustedWithOptions"), "never asks for Accessibility")
        XCTAssertFalse(source.contains("kAXTrustedCheckOptionPrompt"), "never asks for Accessibility")
    }

    func testTheFocusReaderGivesUpWithoutAccessibilityOrAnAnswer() {
        // This test process's own pid: whatever it says, the read must come back quickly and not ask for anything.
        let start = Date()
        _ = FocusedField.isPasswordField(pid: ProcessInfo.processInfo.processIdentifier, trusted: false)
        XCTAssertNil(FocusedField.isPasswordField(pid: ProcessInfo.processInfo.processIdentifier, trusted: false))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
    }
}
