import AppKit
import SwiftUI
import ClockOfficeCore
import ClockOfficeUI

/// A borderless panel that can take typing without pulling the app in front of the one the user is working in.
final class DropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The icon in the menu bar: a count when sessions ask, the dropdown on click, settings on right-click.
@MainActor
final class MenuBar: NSObject {
    let store: Store
    let surface = SurfaceModel(kind: .panel)
    private let login: LoginItem
    private let setupWindow = PhoneSetupWindow()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var panel: DropdownPanel?
    private var outsideClicks: Any?
    private var ownClicks: Any?
    private var top: CGFloat = 0
    var openMainWindow: (() -> Void)?
    /// Whether the main window is open where the user is (not a file picker, not on another desktop).
    var mainWindowOpen: () -> Bool = { false }

    /// `visible: false` is for the test rig: the same object and the same menu, without a second icon in
    /// the real menu bar.
    init(store: Store, visible: Bool = true, login: LoginItem? = nil) {
        self.store = store
        self.login = login ?? LoginItem()
        super.init()
        self.login.look()
        item.isVisible = visible
        if let b = item.button {
            b.image = Assets.menuGlyph() ?? NSImage(systemSymbolName: "circle.grid.3x3.fill", accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.target = self
            b.action = #selector(clicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.setAccessibilityLabel("ClockOffice")
        }
        surface.openMainWindow = { [weak self] in self?.hide(); self?.openMainWindow?() }
        // Switching to another app (⌘-Tab, a Dock click) puts the dropdown away, like any menu.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self, self.isOpen, !self.surface.holdOpen, app != NSRunningApplication.current else { return }
                self.hide()
            }
        }
        surface.onHeight = { [weak self] h in self?.resize(to: h) }
        store.onCount = { [weak self] n in self?.setCount(n) }
    }

    /// The count as it stands beside the icon: nothing when no session asks.
    static func countTitle(_ n: Int) -> NSAttributedString {
        n > 0 ? NSAttributedString(string: " \(n)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold), .baselineOffset: -0.5])
              : NSAttributedString(string: "")
    }

    /// The number of questions, in the menu bar's own text colour so it reads on any wallpaper (pink on a pink
    /// wallpaper did not). Nothing when there are none. Pink stays the mark of a question inside the dropdown.
    func setCount(_ n: Int) {
        guard let b = item.button else { return }
        b.attributedTitle = Self.countTitle(n)
        b.setAccessibilityValue(n == 0 ? "No questions" : "\(n) question\(n == 1 ? "" : "s") for you")
        // The same number on the Dock icon.
        NSApp.dockTile.badgeLabel = n > 0 ? String(n) : nil
    }

    /// The menu-bar icon always gives the dropdown. The order of surfaces is: dropdown, then a session's
    /// conversation inside the dropdown, and only then the window (from "Open ClockOffice" or the Dock icon).
    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            showMenu()
        } else if panel?.isVisible == true {
            hide()
        } else {
            show()
        }
    }

    /// Where the icon sits, for the diagnostics file (a hidden or off-screen icon is the first thing to rule out).
    var diagnostics: String {
        let b = item.button
        let frame = b?.window.map { NSStringFromRect($0.frame) } ?? "no window"
        let screen = b?.window?.screen.map { NSStringFromRect($0.frame) } ?? "no screen"
        return "status item visible=\(item.isVisible) frame=\(frame) screen=\(screen) image=\(b?.image != nil) occluded=\(b?.window?.occlusionState.contains(.visible) == false)"
            + "\ndoor=\(store.doorProblem ?? "listening or starting")"
    }

    // MARK: Dropdown

    var isOpen: Bool { panel?.isVisible == true && !closing }
    /// True when the dropdown is the window the keyboard is in (not a file picker or an alert in front of it).
    var isKey: Bool { isOpen && panel?.isKeyWindow == true }
    private var closing = false
    private var openedAt = Date.distantPast
    private var maxHeight: CGFloat = 600
    /// Where the icon is on screen; the window opens beneath it too.
    var iconFrame: NSRect? {
        guard let button = item.button, let bw = button.window else { return nil }
        return bw.convertToScreen(button.convert(button.bounds, to: nil))
    }

    func show() {
        guard let button = item.button, let bw = button.window, let anchor = iconFrame else { return }
        let visible = (bw.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        maxHeight = max(240, visible.height - 24)

        if panel == nil {
            let p = DropdownPanel(contentRect: NSRect(x: 0, y: 0, width: PanelRoot.width, height: 200),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.isMovable = false
            p.animationBehavior = .none // the open and close motion is ours, below
            panel = p
        }
        guard let panel else { return }
        closing = false
        surface.reset()
        let host = NSHostingView(rootView: PanelRoot().environment(store).environment(surface))
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = [] // this file sizes the dropdown; the content must not also try to
        panel.contentView = host
        // Lay the content out first, so the height used below is today's, not the last opening's.
        // Otherwise, after the list changed, the dropdown reopened at its old height and cut off a row.
        surface.roomForContent = maxHeight - 12
        panel.setContentSize(NSSize(width: PanelRoot.width, height: maxHeight))
        host.layoutSubtreeIfNeeded()
        // Today's height, known before anything is shown (see `PanelRoot.listHeight`).
        let fitted = PanelRoot.listHeight(store)
        if fitted > 20 { surface.contentHeight = fitted }
        let h = min(max(surface.contentHeight + 12, 60), maxHeight)
        // Like a native menu: the left edge sits under the icon, unless the screen edge is in the way.
        let x = min(max(anchor.minX - 10, visible.minX + 8), visible.maxX - PanelRoot.width - 8)
        top = anchor.minY - 6
        let final = NSRect(x: x, y: top - h, width: PanelRoot.width, height: h)
        openedAt = Date()
        // It drops out of the menu bar: 6 points of travel and a fade, 140 ms, eased out.
        panel.alphaValue = 0
        panel.setFrame(Motion.reduced ? final : final.offsetBy(dx: 0, dy: 6), display: true)
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(final, display: true)
        }
        store.watching += 1
        DispatchQueue.main.async { [weak self] in
            button.highlight(true)
            // And once more after the first real frame, in case the measurement arrived late.
            if let self { self.resize(to: self.surface.contentHeight) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            if let self { self.resize(to: self.surface.contentHeight) }
        }

        // Clicks in the app's own window do not reach the watcher below, so the dropdown stayed lying over the
        // window. A click anywhere but in the dropdown or on its icon closes it, as a menu does.
        if ownClicks == nil {
            ownClicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if let self, self.isOpen, !self.surface.holdOpen, let w = event.window,
                   w !== self.panel, w !== self.item.button?.window, w.level == .normal { self.hide() }
                return event
            }
        }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.surface.holdOpen else { return }
                self.hide()
            }
        }
    }

    func hide() {
        if let m = outsideClicks { NSEvent.removeMonitor(m); outsideClicks = nil }
        if let m = ownClicks { NSEvent.removeMonitor(m); ownClicks = nil }
        guard let panel, panel.isVisible, !closing else { return }
        closing = true
        store.watching -= 1
        item.button?.highlight(false)
        // Leaving is quicker than arriving.
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.09
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.closing else { return }
                panel.orderOut(nil)
                panel.contentView = nil // stops the dial animations while nothing is on screen
                self.closing = false
            }
        })
    }

    /// The window follows its content: growing and shrinking from the top edge, in step with the push inside it.
    private func resize(to content: CGFloat) {
        guard let panel, panel.isVisible, !closing else { return }
        let height = min(max(content + 12, 60), maxHeight)
        var f = panel.frame
        guard abs(f.height - height) > 0.5 else { return }
        f.origin.y = top - height
        f.size.height = height
        if Motion.reduced || Date().timeIntervalSince(openedAt) < 0.3 {
            panel.setFrame(f, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                panel.animator().setFrame(f, display: true)
            }
        }
        panel.invalidateShadow()
    }

    // MARK: Settings menu

    private func showMenu() {
        hide() // the menu never opens on top of the dropdown
        let menu = buildMenu()
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// The right-click menu, built fresh each time so its ticks are current.
    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        if let problem = store.doorProblem {
            // Said first: until it is fixed the widget, the dialog words, Allow/Deny and the usage line get nothing.
            let p = menu.addItem(withTitle: problem, action: nil, keyEquivalent: "")
            p.isEnabled = false
            menu.addItem(withTitle: "Try again", action: #selector(openDoorAgain), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Open ClockOffice", action: #selector(openWindow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let s = menu.addItem(withTitle: "Summaries in plain words", action: #selector(toggleSummaries), keyEquivalent: "")
        s.target = self; s.state = store.summariesOn ? .on : .off
        s.toolTip = "Uses a small model through your own Claude Code, inside your plan. Off: wording rules only."
        let l = menu.addItem(withTitle: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
        l.target = self; l.state = login.on == true ? .on : .off
        if login.on == nil || login.waiting {
            l.action = nil // greyed out
            l.toolTip = "macOS isn't saying whether ClockOffice opens at login. Restarting the Mac usually helps."
        }
        login.look() // for the next time the menu opens
        let d = menu.addItem(withTitle: "Show in Dock", action: #selector(toggleDock), keyEquivalent: "")
        d.target = self; d.state = DockIcon.shown ? .on : .off
        d.toolTip = "Off: ClockOffice lives in the menu bar only. Open ClockOffice above still opens the window."
        let h = menu.addItem(withTitle: "Show the words of Claude Code dialogs", action: #selector(toggleHooks), keyEquivalent: "")
        h.target = self; h.state = ClaudeHooks.isInstalled() ? .on : .off
        h.toolTip = "Adds two hook entries to ~/.claude/settings.json (a backup is kept). Off: a dialog shows as “has a question, in its window”."
        let u = menu.addItem(withTitle: "Show usage and model", action: #selector(toggleUsage), keyEquivalent: "")
        u.target = self; u.state = StatusLineRelay.isInstalled() ? .on : .off
        u.toolTip = "Puts a small relay in front of your Claude Code status line in ~/.claude/settings.json (a backup is kept). Your status line stays as it is. Off: no limits or model shown here."
        if let phone = store.phone { menu.addItem(phoneItem(phone)) }
        menu.addItem(.separator())
        let editors = Hosts.editors()
        if editors.isEmpty {
            menu.addItem(withTitle: "No editor found for replying in place", action: nil, keyEquivalent: "")
        }
        for (i, e) in editors.enumerated() {
            let it = menu.addItem(withTitle: "Set up replying in \(e.name)", action: #selector(installExtension(_:)), keyEquivalent: "")
            it.target = self; it.tag = i
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ClockOffice", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    @objc private func openWindow() { hide(); openMainWindow?() }
    @objc private func openDoorAgain() { store.openDoorAgain() }
    @objc private func toggleSummaries() { store.summariesOn.toggle() }

    @objc private func toggleDock() {
        let windowOpen = mainWindowOpen()
        DockIcon.shown.toggle()
        // Leaving the Dock sends the app to the back; an open window comes forward again.
        if windowOpen { DispatchQueue.main.async { [weak self] in self?.openMainWindow?() } }
    }

    @objc private func toggleHooks() {
        let on = !ClaudeHooks.isInstalled()
        do {
            try ClaudeHooks.set(on, backups: Store.supportDirectory.appendingPathComponent("settings-backups"))
            if on {
                alert("Dialog questions will show here",
                      "Two hook entries were added to ~/.claude/settings.json; the previous file is saved in ClockOffice's settings-backups folder. Sessions started from now on use it; running sessions pick it up when they next reload their settings.")
            }
        } catch {
            alert("Nothing was changed", error.localizedDescription)
        }
    }

    @objc private func toggleUsage() {
        let on = !StatusLineRelay.isInstalled()
        do {
            try StatusLineRelay.set(on, scriptDirectory: Store.supportDirectory,
                                    backups: Store.supportDirectory.appendingPathComponent("settings-backups"))
            if !on { store.forgetUsage() }
            if on {
                alert("Usage and model will show here",
                      "A relay was put in front of your status line command in ~/.claude/settings.json; the previous file is saved in ClockOffice's settings-backups folder. Your status line looks the same. The numbers appear once a running session next refreshes its status line.")
            }
        } catch {
            alert("Nothing was changed", error.localizedDescription)
        }
    }

    @objc private func toggleLogin() {
        login.toggle { [weak self] problem in
            if let problem { self?.alert("Couldn't change the login setting", problem) }
        }
    }

    // MARK: Phone page

    private func phoneItem(_ phone: Phone) -> NSMenuItem {
        let item = NSMenuItem(title: "Phone page", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        func note(_ words: String) { sub.addItem(withTitle: words, action: nil, keyEquivalent: "").isEnabled = false }
        func add(_ words: String, _ action: Selector) { sub.addItem(withTitle: words, action: action, keyEquivalent: "").target = self }
        item.state = phone.state == .off ? .off : .on
        switch phone.state {
        case .off:
            note("Off: nothing is shared")
            add("Turn on…", #selector(phoneOn))
        case .starting: note("Starting…")
        case .on(let host):
            note("On: \(host)")
            note(phone.awake.held ? "Keeping the Mac awake while plugged in" : "On battery: the Mac may sleep, and the page with it")
            add("Copy the address for your phone", #selector(phoneCopy))
            add("Set up your phone…", #selector(phoneSetUp))
            if phone.push.isOn { add("Send a test notification", #selector(phoneTest)) }
            add("Lock the phone now", #selector(phoneLock))
        case .failed(let why):
            note("Not working: " + Words.clip(why, 90))
            add("Try again", #selector(phoneRetry))
        }
        if phone.state != .off {
            add("Answer from the phone", #selector(phoneAnswers))
            sub.items.last?.state = phone.answering ? .on : .off
        }
        if phone.gate.isBlocked { add("5 wrong passcodes: let the phone try again", #selector(phoneUnblock)) }
        sub.addItem(.separator())
        if phone.gate.isSet { add("Change the passcode…", #selector(phonePasscode)) }
        if phone.cert.host != nil { add("Make a new certificate…", #selector(phoneRenew)) }
        if phone.state != .off { add("Turn off", #selector(phoneOff)) }
        item.submenu = sub
        return item
    }

    @objc private func phoneOn() {
        guard let phone = store.phone else { return }
        guard phone.gate.isSet || askPasscode(phone) else { return }
        phone.wanted = true
        phoneRetry()
    }

    @objc private func phoneRetry() {
        store.phone?.start { [weak self] problem in
            guard let self, let phone = self.store.phone else { return }
            if let problem { self.alert("The phone page is not on", problem) }
            else if case .on = phone.state { self.phoneSetUp() }
        }
    }

    /// The one-time step on the phone: it learns to recognise this Mac.
    @objc private func phoneSetUp() {
        guard let phone = store.phone else { return }
        hide()
        phone.setUp(visited: { [weak self] in self?.setupWindow.done() }) { [weak self] r in
            switch r {
            case .success(let s): self?.setupWindow.show(s)
            case .failure(let e): self?.alert("The setup can't start", e.localizedDescription)
            }
        }
    }

    @objc private func phoneRenew() {
        guard let phone = store.phone else { return }
        hide(); busy = true
        let a = NSAlert()
        a.messageText = "Make a new certificate?"
        a.informativeText = "Your phone stops recognising this Mac until you set it up once more."
        a.addButton(withTitle: "Make a new one"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        let yes = a.runModal() == .alertFirstButtonReturn
        busy = false
        guard yes else { return }
        phone.renew { [weak self] problem in if let problem { self?.alert("The phone page is not on", problem) } else { self?.phoneSetUp() } }
    }

    @objc private func phoneOff() {
        store.phone?.wanted = false
        store.phone?.stop()
    }

    /// Off at first: from then on whoever unlocks the page can tell Claude what to do on this Mac.
    @objc private func phoneAnswers() {
        guard let phone = store.phone else { return }
        if phone.answering { phone.answering = false; store.showPhone(); return }
        hide(); busy = true
        let a = NSAlert()
        a.messageText = "Let the phone answer?"
        a.informativeText = "With the passcode, the phone can then type into your sessions and press Allow or Deny. Whoever can do that can have Claude change files on this Mac.\n\nFor Allow and Deny, two entries in ~/.claude/settings.json are added or brought up to date, so a request waits up to 12 hours for you. The old file is kept as a backup."
        a.addButton(withTitle: "Let it answer"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        let yes = a.runModal() == .alertFirstButtonReturn
        busy = false
        guard yes else { return }
        do { if !ClaudeHooks.isInstalled() { try ClaudeHooks.set(true, backups: Store.supportDirectory.appendingPathComponent("settings-backups")) } }
        catch { alert("Replies work, Allow and Deny don't yet", error.localizedDescription) }
        phone.answering = true
        store.showPhone()
    }

    @objc private func phoneTest() {
        store.phone?.nudge { [weak self] problem in if let problem { self?.alert("No notification was sent", problem) } }
    }
    @objc private func phoneCopy() { if case .on(let host) = store.phone?.state { copy("https://" + host) } }
    @objc private func phoneLock() { store.phone?.gate.lockNow() }
    @objc private func phoneUnblock() { store.phone?.gate.letTryAgain() }
    @objc private func phonePasscode() { if let phone = store.phone { _ = askPasscode(phone) } }

    private func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

    /// Asks for a passcode twice and sets it. False when the user changed their mind.
    private func askPasscode(_ phone: Phone) -> Bool {
        hide()
        busy = true
        defer { busy = false }
        var problem = ""
        while true {
            let a = NSAlert()
            a.messageText = "Choose a passcode for the phone page"
            a.informativeText = (problem.isEmpty ? "" : problem + "\n\n") + "6 to 12 digits. Don't use your phone's own passcode."
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 60))
            let one = NSSecureTextField(frame: NSRect(x: 0, y: 34, width: 240, height: 24))
            let two = NSSecureTextField(frame: NSRect(x: 0, y: 2, width: 240, height: 24))
            one.placeholderString = "Passcode"; two.placeholderString = "The same again"
            one.nextKeyView = two
            box.addSubview(one); box.addSubview(two)
            a.accessoryView = box
            a.addButton(withTitle: "Set passcode"); a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = one
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { return false }
            if let p = PhoneGate.problem(one.stringValue) { problem = p; continue }
            guard one.stringValue == two.stringValue else { problem = "The two were not the same."; continue }
            if phone.gate.set(one.stringValue) { return true }
            problem = "It could not be saved. Try again."
        }
    }

    /// Installs the small extension that lets ClockOffice type a reply into the exact terminal of an editor window.
    @objc private func installExtension(_ sender: NSMenuItem) {
        let editors = Hosts.editors()
        guard sender.tag < editors.count, let vsix = Assets.url("clockoffice-terminal.vsix") else {
            alert("The extension file is missing from this build", "")
            return
        }
        let e = editors[sender.tag]
        DispatchQueue.global().async {
            let r = Shell.run(e.cli, ["--install-extension", vsix.path, "--force"], timeout: 90)
            DispatchQueue.main.async {
                if r.status == 0 {
                    self.alert("Replying is set up in \(e.name)",
                               "Windows that are already open start using it after a reload: press ⇧⌘P in the editor and choose “Developer: Reload Window”. Terminals keep running.")
                } else {
                    self.alert("Couldn't set it up in \(e.name)", String((r.stderr + r.stdout).prefix(400)))
                }
            }
        }
    }

    /// True while one of the menu's own alerts or the install is up, so nothing else opens under it.
    private(set) var busy = false

    private func alert(_ title: String, _ text: String) {
        hide()
        busy = true
        defer { busy = false }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}
