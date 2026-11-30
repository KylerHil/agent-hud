import AgentHUDCore
import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = AppSettings()
    lazy var model = AppModel(settings: settings)
    var panel: PanelController!
    var statusItem: NSStatusItem!
    /// The collapsed panel, beside the dots. Only there in pill mode.
    var pillItem: NSStatusItem?
    var notifier: Notifier!
    var deskPets: DeskPetsController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = PanelController(model: model)
        notifier = Notifier(model: model)
        model.onTransition = { [unowned self] t, s in notifier.handle(t, s) }
        model.onTick = { [unowned self] in notifier.tick() }
        model.actions = PanelActions(openDashboard: { [unowned self] in openDashboard() },
                                     focusPanel: { [unowned self] in panel.showForTyping() },
                                     showPanel: { [unowned self] in panel.show() },
                                     openCoordinator: { [unowned self] in model.openCoordinator() },
                                     openCoordinatorSession: { [unowned self] id in model.openCoordinator(session: id) },
                                     openCoordinatorPair: { [unowned self] id in model.openCoordinator(pair: id) })
        model.broker.onPairChange = { [unowned self] old, new in notifier.pairChanged(old, new) }
        setUpStatusItem()
        installEditMenu()
        model.start()
        model.updater.canAutoInstall = { [unowned self] in model.counts.attention == 0 }
        model.updater.start()
        if settings.panelVisible { panel.show() }
        applyHotKeys()
        deskPets = DeskPetsController(model: model)
        observeDeskPets()
    }

    /// Desk pets follow their own setting, whether or not the panel is shown.
    private func observeDeskPets() {
        let on = withObservationTracking { settings.deskPets } onChange: { [weak self] in
            Task { @MainActor in self?.observeDeskPets() }
        }
        deskPets.setEnabled(on)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.quickAnswers.save()
        model.history.flush()
    }

    /// Find a session (default ⌃⌥Space) and show/hide the panel (default ⌃⌥A); both set in Settings.
    private func applyHotKeys() {
        HotKeys.shared.unregisterAll()
        if settings.hotkeysEnabled && !model.recordingShortcut {
            let find = settings.findShortcut, show = settings.panelShortcut, pill = settings.collapseShortcut
            let coord = settings.coordinatorShortcut
            HotKeys.shared.register(id: 1, keyCode: find.keyCode, modifiers: find.modifiers) { [weak self] in self?.toggleSearch() }
            HotKeys.shared.register(id: 2, keyCode: show.keyCode, modifiers: show.modifiers) { [weak self] in self?.panel.toggle() }
            HotKeys.shared.register(id: 3, keyCode: pill.keyCode, modifiers: pill.modifiers) { [weak self] in
                // A hidden panel stays hidden.
                guard let self, self.settings.panelVisible else { return }
                self.toggleCollapsed()
            }
            HotKeys.shared.register(id: 4, keyCode: coord.keyCode, modifiers: coord.modifiers) { [weak self] in
                // Again closes it, back to the list.
                guard let self else { return }
                if self.model.mode == .coordinator && self.panel.isVisible && !self.settings.collapsed {
                    self.model.mode = .list
                } else {
                    self.model.openCoordinator()
                }
            }
        }
        withObservationTracking {
            _ = settings.hotkeysEnabled
            _ = settings.findShortcut
            _ = settings.panelShortcut
            _ = settings.collapseShortcut
            _ = settings.coordinatorShortcut
            _ = model.recordingShortcut
        } onChange: { [weak self] in
            Task { @MainActor in self?.applyHotKeys() }
        }
    }

    /// ⌃⌥Space: the panel comes forward with its search field focused; again closes the search.
    private func toggleSearch() {
        if model.searching && panel.isVisible {
            model.endSearch()
        } else {
            model.beginSearch()
            panel.showForTyping()
        }
    }

    /// A menu-bar app has no menu bar, so ⌘C / ⌘V / ⌘A had nothing to trigger: copying from the Coordinator and
    /// pasting into its composer need an Edit menu. It's never shown; it only carries the key equivalents.
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu(title: "Agent HUD")
        main.addItem(appItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// Opening the app again (Finder, Spotlight) while it runs brings the panel back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.collapsed = false
        panel.show()
        return false
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusItem()
        observeCounts()
        observePill()
    }

    // MARK: - Pill

    private struct PillLook: Equatable {
        var on: Bool
        var detail: PillDetail
        var content: AppModel.PillContent?
    }

    private var lastPill: PillLook?

    private func observePill() {
        let look = withObservationTracking {
            PillLook(on: settings.inPillMode, detail: settings.pillDetail,
                     content: settings.inPillMode ? model.pillContent : nil)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePill() }
        }
        guard look != lastPill else { return }
        lastPill = look
        updatePill(look)
    }

    private func updatePill(_ look: PillLook) {
        guard look.on else {
            if let item = pillItem { NSStatusBar.system.removeStatusItem(item) }
            pillItem = nil
            return
        }
        if pillItem == nil {
            // Added after the dots, so macOS puts it just to their left.
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "AgentHUDPill"
            item.button?.target = self
            item.button?.action = #selector(expandFromPill)
            pillItem = item
        }
        guard let button = pillItem?.button else { return }
        button.image = Self.pillImage(look.content, detail: look.detail)
        let c = look.content
        button.toolTip = c.map { "\($0.name): \($0.detail) · click to expand the panel" } ?? "Click to expand the panel"
    }

    /// A capsule: dot, name and (Full) what it's doing. With nothing going on, or at Icon only, an empty capsule
    /// outline, colored by the most urgent state.
    static func pillImage(_ content: AppModel.PillContent?, detail: PillDetail) -> NSImage {
        let height: CGFloat = 20, d: CGFloat = 8, pad: CGFloat = 8
        let color: NSColor = content.map { $0.justFinished ? .controlAccentColor : $0.state.nsColor } ?? .labelColor
        guard let content, detail != .icon else {
            let image = NSImage(size: NSSize(width: 24, height: height), flipped: false) { _ in
                let r = NSRect(x: 2.5, y: (height - 11) / 2, width: 19, height: 11)
                let path = NSBezierPath(roundedRect: r, xRadius: 5.5, yRadius: 5.5)
                path.lineWidth = 1.6
                (content == nil ? NSColor.labelColor : color).setStroke()
                path.stroke()
                if content != nil {
                    color.withAlphaComponent(0.35).setFill()
                    path.fill()
                }
                return true
            }
            image.accessibilityDescription = "Agent HUD pill"
            return image
        }
        let name = NSAttributedString(string: content.name, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ])
        var tail = detail == .full ? content.detail : ""
        if content.more > 0 { tail += (tail.isEmpty ? "" : " ") + "+\(content.more)" }
        let rest = NSAttributedString(string: tail, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: content.state == .needsInput ? NSColor.systemOrange : NSColor.secondaryLabelColor,
        ])
        let gap: CGFloat = 5
        let width = pad + d + gap + name.size().width + (tail.isEmpty ? 0 : gap + rest.size().width) + pad
        let image = NSImage(size: NSSize(width: ceil(width), height: height), flipped: false) { _ in
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height), xRadius: height / 2,
                         yRadius: height / 2).fill()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: pad, y: (height - d) / 2, width: d, height: d)).fill()
            var x = pad + d + gap
            name.draw(at: NSPoint(x: x, y: (height - name.size().height) / 2))
            x += name.size().width + gap
            if !tail.isEmpty { rest.draw(at: NSPoint(x: x, y: (height - rest.size().height) / 2)) }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Agent HUD: \(content.name), \(content.detail)"
        return image
    }

    @objc func expandFromPill() {
        settings.collapsed = false
        panel.show()
    }

    private var lastDots: [AppModel.MenuDot]?

    private func observeCounts() {
        withObservationTracking { _ = model.menuBarDots } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateStatusItem()
                self?.observeCounts()
            }
        }
    }

    /// The eye, always, followed by one colored dot per live session in panel order.
    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let states = model.menuBarDots
        guard states != lastDots else { return }
        lastDots = states
        button.title = ""
        if states.isEmpty {
            let eye = NSImage(systemSymbolName: "eye", accessibilityDescription: "Agent HUD")
            eye?.isTemplate = true // plain template: the system tints it exactly like other menu bar icons
            button.image = eye
        } else {
            button.image = Self.dotsImage(states, withEye: true)
        }
        let c = model.counts
        button.toolTip = "Agent HUD: \(c.attention) need input · \(c.running) running · \(c.idle) idle"
    }

    static let maxDots = 10

    static func dotsImage(_ states: [AppModel.MenuDot], withEye: Bool = false) -> NSImage {
        let shown = Array(states.prefix(maxDots))
        let overflow = states.count - shown.count
        let d: CGFloat = 8, gap: CGFloat = 3, height: CGFloat = 18
        let eye = withEye ? NSImage(systemSymbolName: "eye", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) : nil
        let lead = eye.map { $0.size.width + 6 } ?? 0
        let more = overflow > 0 ? NSAttributedString(string: "+\(overflow)", attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ]) : nil
        let dotsWidth = CGFloat(shown.count) * d + CGFloat(max(0, shown.count - 1)) * gap
        let width = lead + dotsWidth + (more.map { $0.size().width + gap + 1 } ?? 0)
        // Drawn lazily, so dynamic colors (eye, idle gray, "+N") resolve against the menu bar's appearance.
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            if let eye {
                // The image has colored dots, so it can't be a template; tint the eye by hand instead.
                let r = NSRect(x: 0, y: (height - eye.size.height) / 2, width: eye.size.width, height: eye.size.height)
                eye.draw(in: r)
                NSColor.labelColor.set()
                r.fill(using: .sourceAtop)
            }
            for (i, dot) in shown.enumerated() {
                let state = dot.state
                let rect = NSRect(x: lead + CGFloat(i) * (d + gap), y: (height - d) / 2, width: d, height: d)
                (dot.justFinished ? NSColor.controlAccentColor : state.nsColor).setFill()
                NSBezierPath(ovalIn: rect).fill()
                if state == .needsInput { // a ring makes "needs you" readable even for colorblind eyes
                    NSColor.systemOrange.withAlphaComponent(0.45).setStroke()
                    let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -1.5, dy: -1.5))
                    ring.lineWidth = 1.2
                    ring.stroke()
                }
            }
            if let more {
                more.draw(at: NSPoint(x: lead + dotsWidth + gap + 1, y: (height - more.size().height) / 2))
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Agent HUD: " + states.map { $0.justFinished ? "just finished" : $0.state.verb }
            .joined(separator: ", ")
        return image
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let c = model.counts
        let summary = NSMenuItem(title: "\(c.attention) need input · \(c.running) running · \(c.idle) idle",
                                 action: nil, keyEquivalent: "")
        summary.isEnabled = false
        menu.addItem(summary)

        // Every live session, grouped like the panel; click to jump to it.
        let sessions = model.menuBarSessions
        let groups: [(String, (SessionState) -> Bool)] = [
            ("Needs You", { $0 == .needsInput }),
            ("Working", { $0 == .running || $0 == .stale }),
            ("Idle", { ![.needsInput, .running, .stale].contains($0) }),
        ]
        for (title, match) in groups {
            let members = sessions.filter { match(model.displayState($0)) }
            guard !members.isEmpty else { continue }
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: title))
            for s in members { menu.addItem(sessionItem(s)) }
        }
        menu.addItem(.separator())
        let next = add(menu, "Jump to Next Waiting", #selector(focusNextWaiting), "")
        next.isEnabled = model.nextWaiting != nil
        hotkey(add(menu, "Find Session…", #selector(openSwitcher), ""), settings.findShortcut)
        hotkey(add(menu, settings.panelVisible ? "Hide Panel" : "Show Panel", #selector(togglePanel), ""), settings.panelShortcut)
        hotkey(add(menu, settings.collapsed ? "Expand Panel" : "Collapse to Pill", #selector(toggleCollapsed), ""),
               settings.collapseShortcut)
        add(menu, "Show Idle Sessions", #selector(toggleShowIdle), "").state = settings.showIdle ? .on : .off
        menu.addItem(deskPetsItem())
        menu.addItem(pauseItem())
        hotkey(add(menu, "Coordinator", #selector(openCoordinator), ""), settings.coordinatorShortcut)
        add(menu, "Dashboard…", #selector(openDashboard), "")
        if model.canSyncDotOrder {
            add(menu, "Sync Dot Order with AeroSpace", #selector(syncDotOrder), "")
            if !settings.dotOrder.isEmpty { add(menu, "Reset Dot Order", #selector(resetDotOrder), "") }
        }
        menu.addItem(.separator())
        add(menu, "Settings…", #selector(openSettings), ",")
        if let r = model.updater.available {
            add(menu, "Update to \(r.version)…", #selector(installUpdate), "")
        } else {
            add(menu, "Check for Updates…", #selector(checkForUpdates), "")
        }
        add(menu, "Open Event Log", #selector(openLog), "")
        menu.addItem(.separator())
        add(menu, "Quit Agent HUD", #selector(quit), "q")
    }

    /// "web-app  Permission · Bash  · 42s", with the state dot.
    private func sessionItem(_ s: Session) -> NSMenuItem {
        let state = model.displayState(s)
        let age = shortDuration(model.now.timeIntervalSince(model.since(s)))
        let item = NSMenuItem(title: s.projectName, action: #selector(focusSession(_:)), keyEquivalent: "")
        let detail: String
        switch state {
        case .needsInput: detail = s.primaryPending?.reason ?? "needs input"
        case .running: detail = [s.hostLabel, s.currentDetail?.components(separatedBy: " · ").first].compactMap { $0 }
            .joined(separator: " · ")
        case .stale: detail = "quiet"
        default: detail = s.isChat ? "reply ready" : (s.hostLabel ?? s.agent.displayName)
        }
        let title = NSMutableAttributedString(string: s.projectName,
                                              attributes: [.font: NSFont.menuFont(ofSize: 0).bold])
        if let sub = s.subpath {
            title.append(NSAttributedString(string: " › " + sub, attributes: [.font: NSFont.menuFont(ofSize: 0)]))
        }
        title.append(NSAttributedString(string: "   " + [detail, age].filter { !$0.isEmpty }.joined(separator: " · "), attributes: [
            .font: NSFont.menuFont(ofSize: 12),
            .foregroundColor: state == .needsInput ? NSColor.systemOrange : NSColor.secondaryLabelColor,
        ]))
        item.attributedTitle = title
        item.target = self
        item.representedObject = s.id
        item.image = Self.dotsImage([AppModel.MenuDot(state: state, justFinished: model.isJustFinished(s))])
        if state == .needsInput, let p = s.primaryPending {
            item.toolTip = [p.reason, p.detail].compactMap { $0 }.joined(separator: " · ")
        }
        return item
    }

    /// Desk Pets ▸ on/off, size and screen.
    private func deskPetsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Desk Pets", action: nil, keyEquivalent: "")
        item.state = settings.deskPets ? .on : .off
        let sub = NSMenu()
        let show = NSMenuItem(title: "Show Desk Pets", action: #selector(toggleDeskPets), keyEquivalent: "")
        show.target = self
        show.state = settings.deskPets ? .on : .off
        show.toolTip = "A little creature per session along the bottom of the screen. They fade when you point near "
            + "them; hold ⌥ and click a pet or its house."
        sub.addItem(show)
        func choice(_ title: String, _ action: Selector, _ value: String, _ on: Bool) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = value
            i.state = on ? .on : .off
            sub.addItem(i)
        }
        func toggle(_ title: String, _ action: Selector, _ on: Bool) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.state = on ? .on : .off
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "Look"))
        for look in DeskPetLook.allCases {
            choice(look.name, #selector(setDeskPetsLook(_:)), look.rawValue, DeskPetLook(setting: settings.deskPetsLook) == look)
        }
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "Roam"))
        choice("Right Side", #selector(setDeskPetsRoam(_:)), "right", settings.deskPetsRoam != "wide")
        choice("Whole Width", #selector(setDeskPetsRoam(_:)), "wide", settings.deskPetsRoam == "wide")
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "When the Pointer Comes Near"))
        let pointer = DeskPetWorld.PointerMode(rawValue: settings.deskPetsPointer) ?? .fade
        choice("Fade Out", #selector(setDeskPetsPointer(_:)), "fade", pointer == .fade)
        choice("Step Aside", #selector(setDeskPetsPointer(_:)), "aside", pointer == .aside)
        choice("Duck Down", #selector(setDeskPetsPointer(_:)), "duck", pointer == .duck)
        if !ChatWatcher.isTrusted {
            // Pets keep off text you're typing down by them, which needs Accessibility to find the text field.
            let a = NSMenuItem(title: "Also While Typing: Allow Accessibility…", action: #selector(allowDeskPetsTyping), keyEquivalent: "")
            a.target = self
            sub.addItem(a)
        }
        sub.addItem(.separator())
        toggle("Project Colors", #selector(toggleDeskPetsProjectColors), settings.deskPetsProjectColors)
        toggle("What They're Doing", #selector(toggleDeskPetsDoing), settings.deskPetsDoing)
        toggle("Name Tags", #selector(toggleDeskPetsNameTags), settings.deskPetsNameTags)
        toggle("Subagents Follow Along", #selector(toggleDeskPetsSubagents), settings.deskPetsSubagents)
        toggle("Idle Pets Nap Together", #selector(toggleDeskPetsNapPile), settings.deskPetsNapPile)
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "Size"))
        for (i, size) in DeskPetsController.sizes.enumerated() {
            let s = NSMenuItem(title: size.name, action: #selector(setDeskPetsSize(_:)), keyEquivalent: "")
            s.target = self
            s.tag = i
            s.state = settings.deskPetsSize == i ? .on : .off
            sub.addItem(s)
        }
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "Screen"))
        let choices = DeskPetsController.screenChoices()
        let chosen = choices.contains { $0.key == settings.deskPetsScreen } ? settings.deskPetsScreen : ""
        let main = NSMenuItem(title: "Main Screen", action: #selector(setDeskPetsScreen(_:)), keyEquivalent: "")
        main.target = self
        main.representedObject = ""
        main.state = chosen.isEmpty ? .on : .off
        sub.addItem(main)
        for c in choices {
            let s = NSMenuItem(title: c.key, action: #selector(setDeskPetsScreen(_:)), keyEquivalent: "")
            s.target = self
            s.representedObject = c.key
            s.state = chosen == c.key ? .on : .off
            sub.addItem(s)
        }
        item.submenu = sub
        return item
    }

    private func pauseItem() -> NSMenuItem {
        let paused = settings.notificationsPaused
        let item = NSMenuItem(title: paused ? "Notifications Paused Until "
            + Date(timeIntervalSince1970: settings.pausedUntil).formatted(date: .omitted, time: .shortened)
            : "Pause Notifications", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if paused {
            let resume = NSMenuItem(title: "Resume Now", action: #selector(pauseNotifications(_:)), keyEquivalent: "")
            resume.target = self
            resume.tag = 0
            sub.addItem(resume)
            sub.addItem(.separator())
        }
        for (title, minutes) in [("For 15 Minutes", 15), ("For 1 Hour", 60), ("For 3 Hours", 180), ("Until Tomorrow", -1)] {
            let i = NSMenuItem(title: title, action: #selector(pauseNotifications(_:)), keyEquivalent: "")
            i.target = self
            i.tag = minutes
            sub.addItem(i)
        }
        item.submenu = sub
        return item
    }

    /// Shows the global shortcut next to the menu item.
    private func hotkey(_ item: NSMenuItem, _ s: Shortcut) {
        guard settings.hotkeysEnabled, let (key, flags) = s.menuEquivalent else { return }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = flags
    }

    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc func focusSession(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let s = model.store.sessions[id] else { return }
        model.jump(s)
    }

    @objc func pauseNotifications(_ sender: NSMenuItem) {
        switch sender.tag {
        case 0: settings.pausedUntil = 0
        case -1:
            let tomorrow = Calendar.current.startOfDay(for: Date().addingTimeInterval(86400))
            settings.pausedUntil = tomorrow.addingTimeInterval(8 * 3600).timeIntervalSince1970
        default: settings.pausedUntil = Date().addingTimeInterval(Double(sender.tag) * 60).timeIntervalSince1970
        }
    }

    @objc func focusNextWaiting() { if let s = model.nextWaiting { model.jump(s) } }
    @objc func openSwitcher() { toggleSearch() }
    @objc func openDashboard() {
        model.openDashboard()
        panel.show()
    }
    @objc func togglePanel() { panel.toggle() }
    @objc func openCoordinator() { model.openCoordinator() }
    @objc func syncDotOrder() { model.syncDotOrder() }
    @objc func resetDotOrder() { settings.dotOrder = [] }
    @objc func toggleCollapsed() { settings.collapsed.toggle(); panel.show() }
    @objc func toggleShowIdle() { settings.showIdle.toggle() }
    @objc func toggleDeskPets() { settings.deskPets.toggle() }
    @objc func setDeskPetsSize(_ sender: NSMenuItem) { settings.deskPetsSize = sender.tag }
    @objc func setDeskPetsLook(_ sender: NSMenuItem) { settings.deskPetsLook = sender.representedObject as? String ?? "blob" }
    @objc func setDeskPetsRoam(_ sender: NSMenuItem) { settings.deskPetsRoam = sender.representedObject as? String ?? "right" }
    @objc func setDeskPetsPointer(_ sender: NSMenuItem) { settings.deskPetsPointer = sender.representedObject as? String ?? "fade" }
    @objc func toggleDeskPetsProjectColors() { settings.deskPetsProjectColors.toggle() }
    @objc func toggleDeskPetsNameTags() { settings.deskPetsNameTags.toggle() }
    @objc func toggleDeskPetsDoing() { settings.deskPetsDoing.toggle() }
    @objc func allowDeskPetsTyping() { ChatWatcher.requestAccess() }
    @objc func toggleDeskPetsSubagents() { settings.deskPetsSubagents.toggle() }
    @objc func toggleDeskPetsNapPile() { settings.deskPetsNapPile.toggle() }
    @objc func setDeskPetsScreen(_ sender: NSMenuItem) { settings.deskPetsScreen = sender.representedObject as? String ?? "" }
    @objc func checkForUpdates() {
        model.updater.check()
        model.openSettings(.general)
        panel.show()
    }

    @objc func installUpdate() { model.updater.install() }

    @objc func openSettings() {
        model.openSettings()
        panel.show()
    }
    @objc func openLog() { NSWorkspace.shared.activateFileViewerSelecting([Paths.eventsFile]) }
    @objc func quit() { NSApp.terminate(nil) }
}

private extension NSFont {
    var bold: NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}
