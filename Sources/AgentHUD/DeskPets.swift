import AgentHUDCore
import AppKit

/// Desk pets: one small creature per live session, walking along the bottom of the main screen. Off by default;
/// Menu → Desk Pets turns them on, independently of the panel.
///
/// They never get in the way: the window ignores the mouse, so clicks always reach whatever is behind it, and a pet
/// fades almost out when the pointer comes near. Hold ⌥ over a pet to bring it back and click it (jump to its
/// session) or right-click it (menu). Not shown over full-screen apps or in screen recordings and shares.
@MainActor
final class DeskPetsController: NSObject {
    private let model: AppModel
    private var window: NSPanel?
    private var view: DeskPetsView?
    private var world = DeskPetWorld(stage: 0...1)
    private var timer: Timer?
    private var lastStep = Date()
    private var lastSync = Date.distantPast
    private var sessions: [String: Session] = [:]
    /// The lowest local dev-server port in each pet's project: drawn as its house.
    private var homes: [String: PortEndpoint] = [:]
    private var portsByProject: [String: PortEndpoint] = [:]
    /// How many local ports each project folder listens on, for the house sign's "+2".
    private var portCounts: [String: Int] = [:]
    /// Per pet: its project's ports beyond the one its house shows.
    private var morePorts: [String: Int] = [:]
    private var portTask: Task<Void, Never>?
    private var fades: [String: Double] = [:]
    /// Each session's last compaction already seen, so each one deflates its pet exactly once.
    private var seenCompaction: [String: Date] = [:]
    private var hovered: DeskPetsView.Target?
    /// The caret of a text field you're typing in down by the pets: they treat it like the pointer.
    private let typing = TypingWatcher()
    private var screenObserver: NSObjectProtocol?

    static let height: CGFloat = 100
    /// Where pets stand in their window: higher when name tags need room underneath.
    static func ground(nameTags: Bool) -> CGFloat { nameTags ? 20 : 8 }
    private var ground: CGFloat { Self.ground(nameTags: model.settings.deskPetsNameTags) }
    static let maxPets = 8
    /// Small (the original), Medium, Large, Extra Large. Pets are modelled and drawn in Small units, then scaled.
    static let sizes: [(name: String, scale: CGFloat)] = [("Small", 1), ("Medium", 1.25), ("Large", 1.5), ("Extra Large", 1.8)]
    private var scale: CGFloat = 1

    init(model: AppModel) { self.model = model }

    var isRunning: Bool { window != nil }

    func setEnabled(_ on: Bool) { on ? start() : stop() }

    private func start() {
        guard window == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above ordinary windows, below the Agent HUD panel (.floating) and menus.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        // No .fullScreenAuxiliary: pets stay out of full-screen apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.sharingType = .none // not in screenshots, recordings or screen shares
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.setAccessibilityLabel("Desk pets")
        let v = DeskPetsView(frame: .zero)
        v.controller = self
        panel.contentView = v
        window = panel
        view = v
        layOut()
        panel.orderFrontRegardless()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layOut() }
        }
        portTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanPorts()
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
        }
        lastStep = Date()
        lastSync = .distantPast
        tick()
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        portTask?.cancel(); portTask = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        window?.orderOut(nil)
        window = nil
        view = nil
        world = DeskPetWorld(stage: 0...1)
        fades = [:]; hovered = nil; sessions = [:]; homes = [:]
    }

    /// The displays pets can live on, by name. Identical monitors get a number after their name.
    static func screenChoices() -> [(key: String, screen: NSScreen)] {
        var seen: [String: Int] = [:]
        return NSScreen.screens.map { screen in
            let name = screen.localizedName
            seen[name, default: 0] += 1
            return (seen[name]! > 1 ? "\(name) (\(seen[name]!))" : name, screen)
        }
    }

    /// The chosen display; the main screen (with the menu bar) when none was chosen or it's unplugged.
    static func screen(for key: String) -> NSScreen? {
        (key.isEmpty ? nil : screenChoices().first { $0.key == key }?.screen) ?? NSScreen.screens.first
    }

    static func scale(for size: Int) -> CGFloat { sizes[max(0, min(sizes.count - 1, size))].scale }

    /// A strip along the bottom of the chosen screen, above the Dock. Pets live in its right-hand part.
    private func layOut() {
        guard let window, let screen = Self.screen(for: model.settings.deskPetsScreen) else { return }
        scale = Self.scale(for: model.settings.deskPetsSize)
        let vf = screen.visibleFrame
        let frame = NSRect(x: vf.minX, y: vf.minY, width: vf.width, height: (Self.height + ground - 8) * scale)
        if window.frame != frame { window.setFrame(frame, display: false) }
        let w = Double(frame.width / scale)
        let s = model.settings
        world.stage = (s.deskPetsRoam == "wide" ? 28 / Double(scale) : w * 0.42)...(w - 28 / Double(scale))
        world.napPile = s.deskPetsNapPile
        world.pointerMode = DeskPetWorld.PointerMode(rawValue: s.deskPetsPointer) ?? .fade
    }

    // MARK: - Loop

    private func schedule(_ interval: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let window, let view else { return }
        let now = Date()
        let dt = min(0.25, now.timeIntervalSince(lastStep))
        lastStep = now
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var dirty = false
        if now.timeIntervalSince(lastSync) > 0.8 {
            lastSync = now
            let before = scale
            layOut()
            dirty = dirty || before != scale
            dirty = syncFromModel() || dirty
        }
        // Where the pointer is decides fading (or stepping aside, or ducking) and whether a pet can be clicked.
        let mouse = NSEvent.mouseLocation
        let option = NSEvent.modifierFlags.contains(.option)
        let origin = window.frame.origin
        let local = CGPoint(x: (mouse.x - origin.x) / scale, y: (mouse.y - origin.y) / scale)
        let inBand = local.y >= -12 && local.y <= Double(ground) + 64 && local.x >= 0 && local.x <= window.frame.width / scale
        let fadeMode = world.pointerMode == .fade
        // Typing in a text field down here counts like the pointer, so the pets keep off what you're writing.
        typing.poll(band: window.frame)
        let caret = typing.caretX.map { Double(($0 - origin.x) / scale) }
        world.pointer = !fadeMode && !option ? (inBand ? Double(local.x) : caret) : nil

        let animating = world.isAnimating(reduceMotion: reduceMotion)
        world.step(dt: dt, reduceMotion: reduceMotion)
        var nowHovered: DeskPetsView.Target?
        var fading = false
        for p in world.pets {
            let house = homes[p.id].map { _ in p.houseX }
            let lo = min(p.x, house ?? p.x) - 34, hi = max(p.x, house ?? p.x) + 34
            let near = fadeMode && (local.x >= lo && local.x <= hi && inBand || caret.map { $0 >= lo && $0 <= hi } ?? false)
            let g = Double(ground)
            if option && abs(local.x - p.x) < 18 && local.y >= g - 4 && local.y <= g + 40 {
                nowHovered = .pet(p.id)
            } else if option, nowHovered == nil, let house, abs(local.x - house) < 20, local.y >= g - 2, local.y <= g + 46 {
                nowHovered = .house(p.id)
            }
            let goal = near && !option ? 0.1 : 1.0
            let f = fades[p.id] ?? 1
            if abs(f - goal) > 0.001 {
                fades[p.id] = goal > f ? min(goal, f + dt * 6) : max(goal, f - dt * 6)
                fading = true
            }
        }
        fades = fades.filter { id, _ in world.pets.contains { $0.id == id } }
        if nowHovered != hovered {
            hovered = nowHovered
            dirty = true
        }
        // Only a pet or house you're deliberately pointing at with ⌥ takes the click; everything else passes through.
        window.ignoresMouseEvents = hovered == nil

        let gentle = world.wantsGentleFrames(reduceMotion: reduceMotion)
        if animating || fading || dirty || gentle {
            let s = model.settings
            view.scene = DeskPetsView.Scene(pets: world.pets, fades: fades, hovered: hovered,
                                            info: info(), homes: homes, morePorts: morePorts, reduceMotion: reduceMotion, scale: scale,
                                            look: DeskPetLook(setting: s.deskPetsLook), ground: ground,
                                            nameTags: s.deskPetsNameTags, doing: s.deskPetsDoing)
        }
        let busy = world.isAnimating(reduceMotion: reduceMotion) || fading
        schedule(busy ? 1.0 / 30 : gentle ? 1.0 / 15 : 0.15)
    }

    /// One pet per live, visible coding session (chats left out), most urgent first, at most `maxPets`.
    @discardableResult
    private func syncFromModel() -> Bool {
        let live = model.menuBarSessions.filter { !$0.isChat }.prefix(Self.maxPets)
        let before = sessions
        sessions = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        world.sync(live.map { s in
            DeskPetWorld.Want(id: s.id, mood: mood(s), fullness: fullness(s), compacting: isCompacting(s), kids: kids(s))
        })
        for s in live {
            guard let done = s.lastCompactedAt else { continue }
            // A compaction from before the pet appeared (replayed at launch) doesn't play.
            if let seen = seenCompaction[s.id], seen < done, Date().timeIntervalSince(done) < 30 { world.compacted(s.id) }
            seenCompaction[s.id] = done
        }
        for s in live where seenCompaction[s.id] == nil { seenCompaction[s.id] = .distantPast }
        seenCompaction = seenCompaction.filter { id, _ in sessions[id] != nil }
        var claimed = Set<UInt16>()
        homes = [:]
        morePorts = [:]
        for s in live {
            guard let dir = s.root ?? s.cwd, let endpoint = portsByProject[dir], !claimed.contains(endpoint.port) else { continue }
            homes[s.id] = endpoint
            morePorts[s.id] = max(0, (portCounts[dir] ?? 1) - 1)
            claimed.insert(endpoint.port)
        }
        return before != sessions
    }

    /// Context use, 0…1. Right after a compaction the transcript can still show the old, full number until the
    /// next reply, so it's capped for a little while.
    private func fullness(_ s: Session) -> Double {
        let f = model.contextFraction(s) ?? 0
        if let done = s.lastCompactedAt, Date().timeIntervalSince(done) < 20 { return min(f, 0.2) }
        return f
    }

    /// Running subagents, when they follow as little ones.
    private func kids(_ s: Session) -> [String: String] {
        guard model.settings.deskPetsSubagents else { return [:] }
        return Dictionary(s.subagents.values.filter(\.running).map { ($0.id, $0.type) }, uniquingKeysWith: { a, _ in a })
    }

    private func isCompacting(_ s: Session) -> Bool {
        guard let since = s.compactingSince else { return false }
        return Date().timeIntervalSince(since) < 300 // a compaction never takes this long; don't strain forever
    }

    private func mood(_ s: Session) -> DeskPetMood {
        if model.isJustFinished(s) { return .finished }
        switch model.displayState(s) {
        case .needsInput: return .needsYou
        case .running: return .working
        default: return .idle
        }
    }

    private func info() -> [String: DeskPetsView.Info] {
        sessions.mapValues { s in
            let state = model.displayState(s)
            var detail: String
            switch state {
            case .needsInput: detail = s.primaryPending?.reason ?? "needs you"
            case .running: detail = s.currentDetail?.components(separatedBy: " · ").first ?? "working"
            case .stale: detail = "quiet"
            default: detail = model.isJustFinished(s) ? "just finished" : "idle"
            }
            if isCompacting(s) { detail = "compacting its context…" }
            if let f = model.contextFraction(s), f >= 0.6, !isCompacting(s) { detail += " · \(Int(f * 100))% full" }
            let running = s.subagents.values.filter(\.running).map(\.type).sorted()
            if !running.isEmpty { detail += " · " + running.joined(separator: ", ") }
            // The eyes glow in the same color as its menu bar dot; asleep (idle) they're closed, so no glow.
            let glow: NSColor? = model.isJustFinished(s) ? .controlAccentColor
                : [.needsInput, .running, .stale, .unknown].contains(state) ? state.nsColor : nil
            // The bubble: what it's doing this moment, in the panel's words ("Editing DeskPets.swift").
            var doing: String?
            if isCompacting(s) { doing = "Compacting…" }
            else if state == .running, let d = s.currentDetail, !d.isEmpty { doing = AppModel.activity(d) }
            let byProject = model.settings.deskPetsProjectColors
            return .init(name: s.projectName, detail: detail, agent: s.agent, glow: glow,
                         color: byProject ? DeskPetsView.projectColor(s.projectKey) : DeskPetsView.tint(s.agent),
                         collar: byProject, doing: doing)
        }
    }

    /// Local dev servers by project folder, every 20 s while pets are on (editor helpers and Docker left out).
    private func scanPorts() async {
        let known = model.portProjects
        let snapshot = await Task.detached(priority: .utility) { PortScanner.native(projects: known) }.value
        var best: [String: PortEndpoint] = [:]
        var ports: [String: Set<UInt16>] = [:]
        for e in snapshot.endpoints where e.source == .local && e.transport == .tcp {
            guard let path = e.project?.path else { continue }
            if e.port < best[path]?.port ?? .max { best[path] = e }
            ports[path, default: []].insert(e.port)
        }
        portsByProject = best
        portCounts = ports.mapValues(\.count)
        lastSync = .distantPast
    }

    // MARK: - Clicks (only while ⌥ is held over a pet or house)

    func click(_ target: DeskPetsView.Target) {
        switch target {
        case .pet(let id):
            if let s = sessions[id] { model.jump(s) }
        case .house(let id):
            guard let e = homes[id] else { return }
            if let url = e.browserURL { NSWorkspace.shared.open(url) } else { showInPorts(e) }
        }
    }

    func menu(for target: DeskPetsView.Target) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, _ object: Any? = nil) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = object
            menu.addItem(i)
        }
        switch target {
        case .pet(let id):
            if let s = sessions[id] { item("Jump to \(s.projectName)", #selector(menuJump(_:)), id) }
            if let e = homes[id] { item("Show :\(e.port) in Ports", #selector(menuShowInPorts(_:)), id) }
        case .house(let id):
            guard let e = homes[id] else { break }
            if let url = e.url(scheme: "http") { item("Open \(url.absoluteString)", #selector(menuOpenURL(_:)), url) }
            if let url = e.url(scheme: "https") { item("Open \(url.absoluteString)", #selector(menuOpenURL(_:)), url) }
            if let address = e.bindings.first?.connectAddress { item("Copy Address", #selector(menuCopy(_:)), address) }
            item("Show in Ports", #selector(menuShowInPorts(_:)), id)
            if let s = sessions[id] { item("Jump to \(s.projectName)", #selector(menuJump(_:)), id) }
        }
        item("Show Panel", #selector(menuShowPanel))
        menu.addItem(.separator())
        item("Turn Off Desk Pets", #selector(menuTurnOff))
        return menu
    }

    /// The panel's Ports tab, searched to this port.
    private func showInPorts(_ e: PortEndpoint) {
        model.open(.list)
        model.homeTab = .ports
        model.ports.query = String(e.port)
        model.actions.showPanel()
    }

    @objc private func menuJump(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { click(.pet(id)) }
    }
    @objc private func menuShowInPorts(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String, let e = homes[id] { showInPorts(e) }
    }
    @objc private func menuOpenURL(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }
    @objc private func menuCopy(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @objc private func menuShowPanel() { model.actions.showPanel() }
    @objc private func menuTurnOff() { model.settings.deskPets = false }
}

/// Draws the pets. Stateless apart from the scene the controller hands it each frame.
final class DeskPetsView: NSView {
    struct Info: Equatable {
        var name: String
        var detail: String
        var agent: AgentKind
        /// The eyes' faint glow: its state color.
        var glow: NSColor?
        /// Body color: its agent's, or its project's.
        var color: NSColor
        /// Colored by project: a collar in the agent's color keeps Claude and Codex apart.
        var collar = false
        /// What it's doing right now, for its little bubble; nil when it isn't working.
        var doing: String? = nil
    }

    /// What ⌥ is pointing at.
    enum Target: Equatable {
        case pet(String)
        case house(String)
    }

    struct Scene {
        var pets: [DeskPet] = []
        var fades: [String: Double] = [:]
        var hovered: Target?
        var info: [String: Info] = [:]
        var homes: [String: PortEndpoint] = [:]
        /// Per pet: its project's other listening ports, shown as "+2" on the house sign.
        var morePorts: [String: Int] = [:]
        var reduceMotion = false
        var scale: CGFloat = 1
        var look: DeskPetLook = .blob
        var ground: CGFloat = 8
        var nameTags = false
        var doing = true
    }

    weak var controller: DeskPetsController?
    var scene = Scene() { didSet { needsDisplay = true } }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func tint(_ agent: AgentKind) -> NSColor {
        switch agent {
        case .claude: NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case .codex: NSColor(red: 0.30, green: 0.56, blue: 0.98, alpha: 1)
        case .chatgpt: NSColor(white: 0.45, alpha: 1)
        }
    }

    /// A steady color per project, from its name (never Swift's per-launch hash).
    static func projectColor(_ key: String) -> NSColor {
        let name = (key as NSString).lastPathComponent
        let h = name.unicodeScalars.reduce(UInt32(2166136261)) { ($0 ^ $1.value) &* 16777619 }
        return NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.55, brightness: 0.86, alpha: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let g = scene.ground
        ctx.scaleBy(x: scene.scale, y: scene.scale) // everything below is in Small-size units
        // Houses first, so a pet walking past is drawn in front. Their signs are kept, so bubbles can stay off them.
        var signs: [NSRect] = []
        for p in scene.pets {
            guard let home = scene.homes[p.id] else { continue }
            ctx.saveGState()
            ctx.setAlpha(p.presence * (scene.fades[p.id] ?? 1))
            if p.houseDuck > 0.001 {
                // Ducked: sink below the edge, clipped there like a pet, with the sign last to go.
                NSBezierPath(rect: NSRect(x: p.houseX - 110, y: g - 1, width: 220, height: 400)).addClip()
                ctx.translateBy(x: 0, y: -CGFloat(p.houseDuck) * 40)
            }
            let sign = drawHouse(at: p.houseX, ground: g, project: scene.info[p.id]?.name, port: home.port,
                                 more: scene.morePorts[p.id] ?? 0,
                                 highlighted: scene.hovered == .house(p.id))
            if p.houseDuck < 0.5 { signs.append(sign) }
            ctx.restoreGState()
        }
        // Kids behind the grown-ups.
        for p in scene.pets {
            guard let info = scene.info[p.id] else { continue }
            for (k, kid) in p.kids.enumerated() {
                ctx.saveGState()
                ctx.setAlpha(p.presence * kid.presence * (scene.fades[p.id] ?? 1))
                drawKid(kid, k: k, parent: p, info: info, ground: g)
                ctx.restoreGState()
            }
        }
        var tags: [NSRect] = []
        for p in scene.pets {
            ctx.saveGState()
            ctx.setAlpha(p.presence * (scene.fades[p.id] ?? 1))
            drawPet(p, ground: g)
            // A tag that would overlap one already drawn (pets napping in a pile) is left out.
            if scene.nameTags, let info = scene.info[p.id], let r = drawNameTag(info.name, at: CGFloat(p.x), ground: g, avoiding: tags) {
                tags.append(r)
            }
            ctx.restoreGState()
        }
        // What each working pet is doing, in a small bubble over its head. A pet you're pointing at with ⌥
        // shows its full label instead, and a bubble that would cover another is left out.
        if scene.doing {
            var taken: [NSRect] = []
            for p in scene.pets where !p.leaving && p.duck < 0.5 && scene.hovered != .pet(p.id) {
                guard let text = scene.info[p.id]?.doing else { continue }
                let h = DeskPetWorld.shape(p, reduceMotion: true).height
                var y = g + 14 + 20 * h + (p.isFloating ? CGFloat(DeskPetWorld.floatHeight) : 0)
                // Standing by a house: go above its sign rather than cover it.
                let near = signs.filter { abs($0.midX - CGFloat(p.x)) < $0.width / 2 + 70 && $0.maxY + 2 > y }
                if let top = near.map(\.maxY).max() { y = max(y, top + 3) }
                ctx.saveGState()
                ctx.setAlpha(p.presence * (scene.fades[p.id] ?? 1) * (1 - p.duck * 2))
                if let r = drawDoing(text, above: p.x, y: y, avoiding: taken) { taken.append(r) }
                ctx.restoreGState()
            }
        }
        switch scene.hovered {
        case .pet(let id):
            if let p = scene.pets.first(where: { $0.id == id }), let info = scene.info[id] {
                let h = DeskPetWorld.shape(p, reduceMotion: true).height
                drawLabel("\(info.name) · \(info.detail)", above: p.x, y: g + 24 + 20 * h)
            }
        case .house(let id):
            if let p = scene.pets.first(where: { $0.id == id }), let e = scene.homes[id] {
                let process = e.owners.first?.processName ?? e.subtitle
                let action = e.browserURL != nil ? "click to open" : "click to show in Ports"
                drawLabel(":\(e.port) · \(process) · \(e.title) · \(action)", above: p.houseX, y: g + 48)
            }
        case nil: break
        }
    }

    /// Draws the house and its sign ("load-traxx :5037"), returning the sign's frame.
    @discardableResult
    private func drawHouse(at x: Double, ground g: CGFloat, project: String?, port: UInt16, more: Int = 0,
                           highlighted: Bool) -> NSRect {
        // Fixed colors, not light/dark-mode ones: what's behind a pet can be any color in either mode.
        let fill = NSColor(white: 0.97, alpha: 1)
        let stroke = highlighted ? NSColor.controlAccentColor : NSColor(white: 0.42, alpha: 1)
        let base = NSRect(x: x - 14, y: g, width: 28, height: 19)
        fill.setFill()
        let body = NSBezierPath(rect: base)
        body.fill()
        let roof = NSBezierPath()
        roof.move(to: NSPoint(x: x - 18, y: g + 19))
        roof.line(to: NSPoint(x: x, y: g + 32))
        roof.line(to: NSPoint(x: x + 18, y: g + 19))
        roof.close()
        NSColor(white: 0.84, alpha: 1).setFill()
        roof.fill()
        stroke.setStroke()
        body.lineWidth = highlighted ? 1.5 : 1; body.stroke()
        roof.lineWidth = highlighted ? 1.5 : 1; roof.stroke()
        NSColor(red: 1, green: 0.82, blue: 0.34, alpha: 1).setFill() // the light's on: its server is listening
        NSBezierPath(roundedRect: NSRect(x: x + 3, y: g + 8, width: 6, height: 6), xRadius: 1, yRadius: 1).fill()
        NSColor(white: 0.55, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: x - 9, y: g, width: 7, height: 11), xRadius: 1.5, yRadius: 1.5).fill()
        // The project and port on a small sign above the roof, so it reads on any background. It starts at the
        // roof's left edge and runs right, away from its own pet (whose z's rise up to the left).
        let label = NSMutableAttributedString()
        if let project, !project.isEmpty {
            let short = project.count > 14 ? String(project.prefix(13)) + "…" : project
            label.append(NSAttributedString(string: short + " ", attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor(white: 0.35, alpha: 1),
            ]))
        }
        label.append(NSAttributedString(string: ":\(port)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: NSColor(white: 0.2, alpha: 1),
        ]))
        if more > 0 { // its other ports are in the Ports tab
            label.append(NSAttributedString(string: " +\(more)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold), .foregroundColor: NSColor.systemBlue,
            ]))
        }
        let ls = label.size()
        let sign = NSRect(x: x - 18, y: g + 34, width: ls.width + 8, height: ls.height + 2)
        let signPath = NSBezierPath(roundedRect: sign, xRadius: 3, yRadius: 3)
        NSColor(white: 0.97, alpha: 1).setFill(); signPath.fill()
        stroke.setStroke(); signPath.lineWidth = 1; signPath.stroke()
        label.draw(at: NSPoint(x: sign.minX + 4, y: sign.minY + 1))
        return sign
    }

    private func drawPet(_ p: DeskPet, ground g: CGFloat) {
        guard let info = scene.info[p.id] else { return }
        let look = scene.look
        let rm = scene.reduceMotion
        let x = CGFloat(p.x + DeskPetWorld.shiver(p, reduceMotion: rm)), f = CGFloat(p.facing)
        let hop = CGFloat(DeskPetWorld.hop(p, reduceMotion: rm))
        var lift = hop * 9
        let bloat = CGFloat(DeskPetWorld.bloat(p.fullness))
        let shape = DeskPetWorld.shape(p, reduceMotion: rm)
        let pose = DeskPetWorld.pressPose(p, reduceMotion: rm)
        let squish = CGFloat(pose?.squish ?? 0)
        let bw = 24 * CGFloat(shape.width), bh = 20 * CGFloat(shape.height)
        let floating = p.isFloating && look != .bot
        if look == .wisp && pose == nil { lift += 4 } // wisps hover
        let legLength: CGFloat
        switch look {
        case .wisp: legLength = 0
        case .bot: legLength = 6 * (1 - squish * 0.4)
        default: legLength = floating ? 0 : 4 * (1 - bloat * 0.5) * (1 - squish)
        }
        // Ducking: sink below the edge, so only the top of its head and eyes show.
        let sink = CGFloat(p.duck) * (bh * 0.72 + legLength + 4)
        let by = g + legLength + lift - sink
        let top = by + 2 + bh
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if p.duck > 0.001 { NSBezierPath(rect: NSRect(x: x - 120, y: g - 1, width: 240, height: 400)).addClip() }

        // Shadow: smaller and fainter the higher it is.
        if p.duck < 0.5 {
            NSColor.black.withAlphaComponent(max(0.05, 0.16 - lift * 0.009)).setFill()
            let sw = max(10, bw * 0.92 - lift * 1.2)
            NSBezierPath(ovalIn: NSRect(x: x - sw / 2, y: g - 2, width: sw, height: 4)).fill()
        }

        let body = DeskPetBody(x: x, by: by, ground: g, bw: bw, bh: bh, facing: f, color: info.color,
                               walking: p.isWalking && !rm, floating: floating, clock: p.clock, odometer: p.x)
        let eyes = drawBody(look, body)
        if info.collar {
            Self.tint(info.agent).setFill()
            let cy = look == .bot ? by + 3.5 : by + 2 + bh * 0.22
            NSBezierPath(roundedRect: NSRect(x: x - bw * 0.32, y: cy, width: bw * 0.64, height: 3.2), xRadius: 1.6, yRadius: 1.6).fill()
        }

        // Nearly bursting: strain marks on its sides.
        let shivering = bloat > CGFloat(DeskPetWorld.shakeAt) && DeskPetWorld.shiver(p, reduceMotion: rm) != 0
        if bloat > CGFloat(DeskPetWorld.shakeAt) && pose == nil {
            let strain = NSBezierPath()
            for side in [CGFloat(-1), 1] {
                let sx = x + side * (bw / 2 + 3)
                for k in 0..<2 {
                    let sy = by + 2 + bh * (0.4 + CGFloat(k) * 0.25)
                    strain.move(to: NSPoint(x: sx, y: sy)); strain.line(to: NSPoint(x: sx + side * 3, y: sy + 1.5))
                }
            }
            strain.lineCapStyle = .round
            NSColor.white.setStroke(); strain.lineWidth = 3; strain.stroke()
            NSColor(white: 0.25, alpha: 1).setStroke(); strain.lineWidth = 1.3; strain.stroke()
        }

        // Eyes, with a soft glow in its state color (none asleep).
        let reading = p.mood == .working && pose == nil && !floating
        let state: DeskPetEyes = p.isAsleep ? .closed
            : (squish > 0.15 || shivering) ? .squint
            : reading ? .open(lookUp: -1.2, glance: 0) // eyes down on its book
            : .open(lookUp: pose != nil ? 1.3 : 0, glance: pose == nil ? f * 0.8 : 0)
        if let glow = info.glow, !p.isAsleep {
            let strength = 0.55 + 0.25 * min(1, hop)
            for e in eyes { drawGlow(at: e, radius: look == .bot ? 5.5 : 7.5, color: glow, alpha: strength) }
        }
        drawEyes(look, eyes, state, glow: info.glow, body: body)

        // Puffed cheeks as it fills, and a sweat drop when it's nearly full.
        if bloat > 0.3 && (look == .blob || look == .wisp), eyes.count == 2 {
            NSColor.systemPink.withAlphaComponent(0.4 * min(1, (bloat - 0.3) / 0.4)).setFill()
            for e in eyes {
                let cx = e.x + (e.x < x ? -3.5 : 3.5)
                NSBezierPath(ovalIn: NSRect(x: cx - 3.5, y: e.y - 7.5, width: 7, height: 4)).fill()
            }
        }
        if bloat > 0.6 && pose == nil {
            let dx = x + bw / 2 - 4, dy = top - 9
            let drop = NSBezierPath()
            drop.move(to: NSPoint(x: dx, y: dy + 8))
            drop.curve(to: NSPoint(x: dx, y: dy), controlPoint1: NSPoint(x: dx + 4.5, y: dy + 2.5), controlPoint2: NSPoint(x: dx + 4, y: dy))
            drop.curve(to: NSPoint(x: dx, y: dy + 8), controlPoint1: NSPoint(x: dx - 4, y: dy), controlPoint2: NSPoint(x: dx - 4.5, y: dy + 2.5))
            NSColor(red: 0.55, green: 0.8, blue: 1, alpha: 0.95).setFill()
            drop.fill()
        }

        if let pose { drawPress(pose, x: x, by: by, top: top, bw: bw, bloat: CGFloat(DeskPetWorld.bloat(p.fullness)), squish: squish) }

        // Working: it reads an open book held in front of it, turning a page now and then.
        if reading {
            let eyeY = eyes.map(\.y).min() ?? by + bh * 0.5
            drawBook(x: x, y: max(by - 1, eyeY - 14), clock: rm ? 0 : p.clock)
        }

        // After the press lets go: the compacted summary pops out as a little cube and lands beside it.
        let releasing = p.sincePress < DeskPetWorld.releaseLength && !rm
        if releasing {
            let t = CGFloat(p.sincePress / DeskPetWorld.releaseLength)
            let endX = x + bw / 2 + 9, endY = g
            let cx = x + (endX - x) * t
            let cy = top + 6 + (endY - top - 6) * t + 34 * t * (1 - t) * 2
            drawBox(NSRect(x: cx - 5, y: cy, width: 10, height: 9))
        }

        switch p.mood {
        case .needsYou where pose == nil:
            let c = NSPoint(x: x + bw / 2 + 1, y: top + 8)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 7.5, y: c.y - 7.5, width: 15, height: 15)).fill()
            let bang = NSAttributedString(string: "!", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .heavy), .foregroundColor: NSColor.white,
            ])
            let s = bang.size()
            bang.draw(at: NSPoint(x: c.x - s.width / 2, y: c.y - s.height / 2))
        case .idle where p.isAsleep:
            // Rising up and to the left, away from its house (which sits to its right).
            for (dx, dy, size) in [(CGFloat(-6), CGFloat(0), CGFloat(11)), (-14, 9, 9), (-20, 16, 7)] {
                Self.drawOutlined("z", font: .systemFont(ofSize: size, weight: .heavy), centeredAt: x + dx, y: top + dy)
            }
        default: break
        }
        if look == .bot { drawAntenna(body, light: p.isAsleep ? nil : info.glow) }

        // Sparkles: a just-finished turn, or springing back after the press.
        let sparkle = p.mood == .finished && p.clock < 3 ? p.clock : (p.sincePress < 1.8 ? p.sincePress * 1.6 : nil)
        if let t = sparkle {
            NSColor.controlAccentColor.withAlphaComponent(max(0, 1 - t / 3)).setFill()
            for k in 0..<6 {
                let a = Double(k) / 6 * 2 * .pi + t * 1.6
                let r = Double(bw) * 0.8 + 4
                NSBezierPath(ovalIn: NSRect(x: x + CGFloat(cos(a) * r) - 1.8, y: by + bh * 0.5 + CGFloat(sin(a) * r * 0.7) - 1.8,
                                            width: 3.6, height: 3.6)).fill()
            }
        }
    }

    /// A subagent: a little copy of its pet, trotting behind, eyes in the working color.
    private func drawKid(_ kid: DeskPet.Kid, k: Int, parent p: DeskPet, info: Info, ground g: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let x = CGFloat(kid.x)
        ctx.saveGState()
        ctx.translateBy(x: x, y: g); ctx.scaleBy(x: 0.55, y: 0.55); ctx.translateBy(x: -x, y: -g)
        let trotting = abs(kid.x - DeskPetWorld.kidSpot(p, k)) > 1 || p.isWalking
        let bounce = trotting && !scene.reduceMotion ? abs(CGFloat(sin(p.clock * 10 + Double(k)))) * 3 : 0
        let legs: CGFloat = scene.look == .wisp ? 4 : scene.look == .bot ? 6 : 4
        let body = DeskPetBody(x: x, by: g + legs + bounce, ground: g, bw: 24, bh: 20, facing: CGFloat(p.facing),
                               color: info.color, walking: trotting, floating: false, clock: p.clock + Double(k), odometer: kid.x)
        NSColor.black.withAlphaComponent(0.14).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 10, y: g - 2, width: 20, height: 4)).fill()
        let eyes = drawBody(scene.look, body)
        let glow = NSColor.systemGreen
        for e in eyes { drawGlow(at: e, radius: 7, color: glow, alpha: 0.55) }
        drawEyes(scene.look, eyes, .open(lookUp: 0, glance: CGFloat(p.facing) * 0.8), glow: glow, body: body)
        ctx.restoreGState()
    }

    private func drawNameTag(_ name: String, at x: CGFloat, ground g: CGFloat, avoiding taken: [NSRect]) -> NSRect? {
        let short = name.count > 16 ? String(name.prefix(15)) + "…" : name
        let text = NSAttributedString(string: short, attributes: [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let s = text.size()
        let pill = NSRect(x: x - s.width / 2 - 5, y: g - 15, width: s.width + 10, height: s.height + 2)
        if taken.contains(where: { $0.insetBy(dx: -3, dy: 0).intersects(pill) }) { return nil }
        NSColor(white: 0.12, alpha: 0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        text.draw(at: NSPoint(x: pill.minX + 5, y: pill.minY + 1))
        return pill
    }

    /// An open book, held up in front of it: a cover, two cream pages with a few lines, and every few seconds
    /// a page lifting over from right to left.
    private func drawBook(x: CGFloat, y: CGFloat, clock: Double) {
        let w: CGFloat = 7, h: CGFloat = 6 // each page
        let cover = NSBezierPath()
        cover.move(to: NSPoint(x: x - w - 1.5, y: y + 1)); cover.line(to: NSPoint(x: x, y: y - 1.5))
        cover.line(to: NSPoint(x: x + w + 1.5, y: y + 1)); cover.line(to: NSPoint(x: x + w + 1.5, y: y + h + 1))
        cover.line(to: NSPoint(x: x, y: y + h - 1)); cover.line(to: NSPoint(x: x - w - 1.5, y: y + h + 1)); cover.close()
        NSColor(red: 0.30, green: 0.36, blue: 0.78, alpha: 1).setFill(); cover.fill()
        let paper = NSColor(red: 1, green: 0.98, blue: 0.92, alpha: 1)
        let ink = NSColor(white: 0.55, alpha: 1)
        for side in [CGFloat(-1), 1] {
            let page = NSBezierPath()
            page.move(to: NSPoint(x: x, y: y)); page.line(to: NSPoint(x: x + side * w, y: y + 1.5))
            page.line(to: NSPoint(x: x + side * w, y: y + h + 0.5)); page.line(to: NSPoint(x: x, y: y + h - 1)); page.close()
            paper.setFill(); page.fill()
            let lines = NSBezierPath()
            for k in 1...2 {
                let ly = y + CGFloat(k) * 2 + 0.3
                lines.move(to: NSPoint(x: x + side * 1.8, y: ly)); lines.line(to: NSPoint(x: x + side * (w - 1.8), y: ly + 1.1))
            }
            ink.setStroke(); lines.lineWidth = 0.6; lines.stroke()
        }
        NSColor(white: 0.45, alpha: 1).setStroke()
        let spine = NSBezierPath(); spine.move(to: NSPoint(x: x, y: y)); spine.line(to: NSPoint(x: x, y: y + h - 1))
        spine.lineWidth = 0.7; spine.stroke()
        // Turning a page: for 0.5 s out of every 4, a page swings across the spine.
        let t = clock.truncatingRemainder(dividingBy: 4)
        if t < 0.5 {
            let reach = w * CGFloat(cos(t / 0.5 * .pi)) // +w (right) → −w (left)
            let page = NSBezierPath()
            page.move(to: NSPoint(x: x, y: y)); page.line(to: NSPoint(x: x + reach, y: y + 1.5 + 2 * CGFloat(sin(t / 0.5 * .pi))))
            page.line(to: NSPoint(x: x + reach, y: y + h + 0.5 + 2 * CGFloat(sin(t / 0.5 * .pi)))); page.line(to: NSPoint(x: x, y: y + h - 1)); page.close()
            paper.blended(withFraction: 0.08, of: .black)?.setFill(); page.fill()
            NSColor(white: 0.6, alpha: 1).setStroke(); page.lineWidth = 0.5; page.stroke()
        }
    }

    private func drawBox(_ box: NSRect) {
        NSColor(red: 0.79, green: 0.61, blue: 0.38, alpha: 1).setFill()
        NSBezierPath(roundedRect: box, xRadius: 1.5, yRadius: 1.5).fill()
        NSColor(red: 0.55, green: 0.41, blue: 0.24, alpha: 1).setStroke()
        let tape = NSBezierPath(); tape.move(to: NSPoint(x: box.midX, y: box.minY)); tape.line(to: NSPoint(x: box.midX, y: box.maxY))
        tape.lineWidth = 1; tape.stroke()
    }

    /// The compactor: a hazard-striped plate on a piston, stomping down; air bursts out the sides.
    private func drawPress(_ pose: (drop: Double, squish: Double), x: CGFloat, by: CGFloat, top: CGFloat, bw: CGFloat,
                           bloat: CGFloat, squish: CGFloat) {
        let plateW = max(bw + 14, 38), plateH: CGFloat = 8
        let unsquishedTop = by + 2 + 20 * (1 + 0.85 * bloat)
        let plateY = pose.drop <= 1 ? unsquishedTop + CGFloat(1 - pose.drop) * 36 : top
        let ceiling = bounds.height / max(scene.scale, 0.1)
        NSColor(white: 0.5, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: x - 2.5, y: plateY + plateH, width: 5, height: max(0, ceiling - plateY - plateH))).fill()
        let plate = NSRect(x: x - plateW / 2, y: plateY, width: plateW, height: plateH)
        let platePath = NSBezierPath(roundedRect: plate, xRadius: 2, yRadius: 2)
        NSColor(red: 0.98, green: 0.78, blue: 0.1, alpha: 1).setFill()
        platePath.fill()
        NSGraphicsContext.saveGraphicsState()
        platePath.addClip()
        NSColor(white: 0.15, alpha: 1).setFill()
        var sx = plate.minX - plateH
        while sx < plate.maxX {
            let stripe = NSBezierPath()
            stripe.move(to: NSPoint(x: sx, y: plate.minY)); stripe.line(to: NSPoint(x: sx + 4, y: plate.minY))
            stripe.line(to: NSPoint(x: sx + 4 + plateH, y: plate.maxY)); stripe.line(to: NSPoint(x: sx + plateH, y: plate.maxY))
            stripe.close(); stripe.fill()
            sx += 9
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0.25, alpha: 1).setStroke()
        platePath.lineWidth = 1; platePath.stroke()
        guard squish > 0.3 else { return }
        for side in [CGFloat(-1), 1] {
            for k in 0..<3 {
                let t = CGFloat(k) / 3
                let r = 2.5 + squish * 2.5 - t
                let px = x + side * (bw / 2 + 4 + squish * 10 + t * 8)
                let py = by + 3 + t * 5
                let puff = NSBezierPath(ovalIn: NSRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
                NSColor.white.withAlphaComponent(0.85 * squish * (1 - t * 0.5)).setFill()
                puff.fill()
                NSColor(white: 0.45, alpha: 0.7 * squish * (1 - t * 0.5)).setStroke()
                puff.lineWidth = 0.8; puff.stroke()
            }
        }
    }

    func drawGlow(at c: NSPoint, radius r: CGFloat, color: NSColor, alpha: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let rgb = color.usingColorSpace(.sRGB) else { return }
        let light = rgb.blended(withFraction: 0.35, of: .white) ?? rgb
        let colors = [light.withAlphaComponent(alpha).cgColor, light.withAlphaComponent(alpha * 0.45).cgColor,
                      light.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors,
                                        locations: [0, 0.45, 1]) else { return }
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
        ctx.restoreGState()
    }

    /// A small speech bubble with a tail down to the pet. Fixed colors: it floats over any window, light or dark.
    private func drawDoing(_ text: String, above x: Double, y: CGFloat, avoiding taken: [NSRect]) -> NSRect? {
        let s = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .medium), .foregroundColor: NSColor(white: 0.13, alpha: 1),
        ])
        let size = s.size()
        let w = size.width + 12, hgt = size.height + 4
        let rx = max(4, min(bounds.width / scene.scale - w - 4, CGFloat(x) - w / 2))
        let rect = NSRect(x: rx, y: y + 4, width: w, height: hgt)
        if taken.contains(where: { $0.insetBy(dx: -4, dy: 0).intersects(rect) }) { return nil }
        let tipX = max(rect.minX + 7, min(rect.maxX - 7, CGFloat(x)))
        let bubble = NSBezierPath(roundedRect: rect, xRadius: hgt / 2, yRadius: hgt / 2)
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: tipX - 3.5, y: rect.minY + 0.5))
        tail.line(to: NSPoint(x: tipX, y: rect.minY - 3.5))
        tail.line(to: NSPoint(x: tipX + 3.5, y: rect.minY + 0.5))
        tail.close()
        bubble.append(tail)
        NSGraphicsContext.current?.cgContext.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2,
                                                         color: NSColor.black.withAlphaComponent(0.35).cgColor)
        NSColor(white: 0.98, alpha: 0.97).setFill()
        bubble.fill()
        NSGraphicsContext.current?.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
        s.draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 2))
        return rect
    }

    private func drawLabel(_ text: String, above x: Double, y: CGFloat) {
        let s = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ])
        let size = s.size()
        let w = min(size.width + 16, 320)
        var rx = CGFloat(x) - w / 2
        rx = max(4, min(bounds.width / scene.scale - w - 4, rx))
        let rect = NSRect(x: rx, y: y, width: w, height: size.height + 6)
        NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
        let bg = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        bg.fill()
        NSColor.separatorColor.setStroke(); bg.lineWidth = 0.5; bg.stroke()
        s.draw(with: rect.insetBy(dx: 8, dy: 3), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
    }

    /// Mid-tone indigo with a white halo: a middle brightness stands out on a white window and a black one alike,
    /// in light or dark mode, and the halo lifts it off busy wallpapers.
    static let sleepInk = NSColor(red: 0.36, green: 0.40, blue: 0.95, alpha: 1)

    static func drawOutlined(_ text: String, font: NSFont, centeredAt x: CGFloat, y: CGFloat) {
        let halo = NSAttributedString(string: text, attributes: [
            .font: font, .strokeColor: NSColor.white, .strokeWidth: 14.0, // positive: stroke only
        ])
        let ink = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: sleepInk])
        let size = ink.size()
        let at = NSPoint(x: x - size.width / 2, y: y)
        halo.draw(at: at)
        ink.draw(at: at)
    }

    // Only reached while the controller has ⌥-hovered a pet or house and turned mouse events on.
    override func mouseDown(with event: NSEvent) {
        guard let target = scene.hovered else { return }
        controller?.click(target)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let target = scene.hovered, let menu = controller?.menu(for: target) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

// MARK: - Snapshot

extension DeskPetsView {
    /// `AgentHUD --snapshot-pets <file.png>`: every pet state in every look, on a white window and a dark one, plus
    /// the extras (project colors, name tags, subagents, nap pile, ducking), at 2x. Live pets are hidden from
    /// screenshots, so this is how their drawing gets checked by eye.
    @MainActor
    static func renderSheet(to path: String) {
        func steps(_ w: inout DeskPetWorld, _ seconds: Double) {
            for _ in 0..<Int(seconds * 60) { w.step(dt: 1.0 / 60) }
        }
        func one(_ want: DeskPetWorld.Want, slot: Int, napPile: Bool = false, _ setUp: (inout DeskPetWorld) -> Void) -> DeskPet? {
            var w = DeskPetWorld(stage: Double(slot) * 90...Double(slot) * 90 + 90, seed: 4)
            w.napPile = napPile
            w.sync([want])
            setUp(&w)
            return w.pets.first
        }
        let green = NSColor.systemGreen, orange = NSColor.systemOrange, blue = NSColor.controlAccentColor
        let claude = tint(.claude), codex = tint(.codex)
        typealias Case = (String, DeskPetWorld.Want, NSColor?, AgentKind, (inout DeskPetWorld) -> Void)
        let states: [Case] = [
            ("working", .init(id: "working", mood: .working), green, .claude, { steps(&$0, 0.5) }),
            ("needs you", .init(id: "needs", mood: .needsYou), orange, .claude, { steps(&$0, 2.8 + 0.21) }),
            ("finished", .init(id: "finished", mood: .finished), blue, .codex, { steps(&$0, 1) }),
            ("asleep", .init(id: "asleep", mood: .idle), nil, .claude, { steps(&$0, 1) }),
            ("nearly full", .init(id: "full", mood: .working, fullness: 0.99), green, .codex, { steps(&$0, 3.3) }),
            ("pressed", .init(id: "pressed", mood: .working, fullness: 0.97, compacting: true), green, .claude,
             { steps(&$0, 0.65) }),
            ("spring back", .init(id: "spring", mood: .working, fullness: 0.97, compacting: true), green, .claude, { w in
                steps(&w, 1); w.compacted("spring")
                var guardSteps = 0
                while w.pets.first?.isPressed == true && guardSteps < 600 { w.step(dt: 1.0 / 60); guardSteps += 1 }
                steps(&w, 0.4)
            }),
        ]
        var statePets: [DeskPet] = [], stateInfo: [String: Info] = [:]
        for (i, c) in states.enumerated() {
            guard let p = one(c.1, slot: i, c.4) else { continue }
            statePets.append(p)
            stateInfo[p.id] = Info(name: c.0, detail: "", agent: c.3, glow: c.2, color: c.3 == .claude ? claude : codex,
                                   doing: p.mood == .working && p.press == nil && !p.isFloating ? "Editing DeskPets.swift" : nil)
        }
        // Extras: project colors + collars, a parent with two subagents, a nap pile of two, and a ducked pet.
        var extraPets: [DeskPet] = [], extraInfo: [String: Info] = [:]
        for (i, (name, agent)) in [("load-traxx", AgentKind.claude), ("Dustcaster", .claude)].enumerated() {
            if let p = one(.init(id: name, mood: .working), slot: i, { steps(&$0, 0.5) }) {
                extraPets.append(p)
                extraInfo[name] = Info(name: name, detail: "", agent: agent, glow: green, color: projectColor(name), collar: true)
            }
        }
        if let p = one(.init(id: "parent", mood: .working, kids: ["1": "Explore", "2": "Plan"]), slot: 3, { steps(&$0, 3) }) {
            extraPets.append(p)
            extraInfo["parent"] = Info(name: "projectissuetracker", detail: "", agent: .codex, glow: green, color: codex)
        }
        var pile = DeskPetWorld(stage: 0...540, seed: 4)
        pile.napPile = true
        pile.sync([.init(id: "nap1", mood: .idle), .init(id: "nap2", mood: .idle)])
        steps(&pile, 30)
        for p in pile.pets {
            extraPets.append(p)
            extraInfo[p.id] = Info(name: "agent-watch", detail: "", agent: .claude, glow: nil, color: claude)
        }
        var ducker = DeskPetWorld(stage: 540...630, seed: 4)
        ducker.pointerMode = .duck
        ducker.sync([.init(id: "duck", mood: .working)])
        steps(&ducker, 0.3); ducker.pointer = ducker.pets[0].x; steps(&ducker, 0.15)
        extraPets += ducker.pets
        extraInfo["duck"] = Info(name: "half ducked", detail: "", agent: .claude, glow: green, color: claude)

        let home = PortEndpoint(bindings: [PortBinding(address: "127.0.0.1", port: 3000)],
                                project: PortProject(name: "web-app", path: "/tmp/web-app", evidence: "sample"))
        let scale: CGFloat = 2
        let width = CGFloat(states.count) * 90 * scale
        var rows: [(String, NSColor, NSAppearance.Name, Scene)] = []
        for look in DeskPetLook.allCases {
            for (bgName, bg) in [("white window", NSColor.white), ("dark window", NSColor(white: 0.12, alpha: 1))] {
                rows.append(("\(look.name) · \(bgName)", bg, bgName.hasPrefix("white") ? .aqua : .darkAqua,
                             Scene(pets: statePets, info: stateInfo, homes: ["asleep": home], morePorts: ["asleep": 2], scale: scale, look: look)))
            }
        }
        rows.append(("Extras: project colors, subagents, nap pile, ducking, name tags · white window", .white, .aqua,
                     Scene(pets: extraPets, info: extraInfo, scale: scale, look: .blob, ground: DeskPetsController.ground(nameTags: true),
                           nameTags: true)))
        let labelH: CGFloat = 22
        let rowHeights = rows.map { (DeskPetsController.height + $0.3.ground - 8) * scale }
        let sheet = NSImage(size: NSSize(width: width, height: rowHeights.reduce(0, +) + labelH * CGFloat(rows.count)))
        sheet.lockFocus()
        var y = sheet.size.height
        for (row, h) in zip(rows, rowHeights) {
            y -= labelH
            NSColor(white: 0.5, alpha: 1).setFill()
            NSRect(x: 0, y: y, width: width, height: labelH).fill()
            NSAttributedString(string: row.0, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                           .foregroundColor: NSColor.white]).draw(at: NSPoint(x: 8, y: y + 3))
            y -= h
            row.1.setFill()
            NSRect(x: 0, y: y, width: width, height: h).fill()
            let size = NSSize(width: width, height: h)
            let view = DeskPetsView(frame: NSRect(origin: .zero, size: size))
            view.appearance = NSAppearance(named: row.2)
            view.scene = row.3
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            image.draw(in: NSRect(x: 0, y: y, width: width, height: h))
        }
        sheet.unlockFocus()
        guard let tiff = sheet.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }
}
