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
    private var portTask: Task<Void, Never>?
    private var fades: [String: Double] = [:]
    /// Each session's last compaction already seen, so each one deflates its pet exactly once.
    private var seenCompaction: [String: Date] = [:]
    private var hovered: DeskPetsView.Target?
    private var screenObserver: NSObjectProtocol?

    static let height: CGFloat = 100
    static let ground: CGFloat = 8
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
        let frame = NSRect(x: vf.minX, y: vf.minY, width: vf.width, height: Self.height * scale)
        if window.frame != frame { window.setFrame(frame, display: false) }
        let w = Double(frame.width / scale)
        world.stage = (w * 0.42)...(w - 28 / Double(scale))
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
        let animating = world.isAnimating(reduceMotion: reduceMotion)
        world.step(dt: dt, reduceMotion: reduceMotion)

        // Where the pointer is decides fading and whether a pet can be clicked.
        let mouse = NSEvent.mouseLocation
        let option = NSEvent.modifierFlags.contains(.option)
        let origin = window.frame.origin
        let local = CGPoint(x: (mouse.x - origin.x) / scale, y: (mouse.y - origin.y) / scale)
        var nowHovered: DeskPetsView.Target?
        var fading = false
        for p in world.pets {
            let house = homes[p.id].map { _ in DeskPetsView.houseX(p) }
            let lo = min(p.x, house ?? p.x) - 34, hi = max(p.x, house ?? p.x) + 34
            let near = local.x >= lo && local.x <= hi && local.y >= -12 && local.y <= Double(Self.ground) + 64
            let g = Double(Self.ground)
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
            view.scene = DeskPetsView.Scene(pets: world.pets, fades: fades, hovered: hovered,
                                            info: info(), homes: homes, reduceMotion: reduceMotion, scale: scale)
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
            DeskPetWorld.Want(id: s.id, mood: mood(s), fullness: fullness(s), compacting: isCompacting(s))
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
        for s in live {
            guard let dir = s.root ?? s.cwd, let endpoint = portsByProject[dir], !claimed.contains(endpoint.port) else { continue }
            homes[s.id] = endpoint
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
            // The eyes glow in the same color as its menu bar dot; asleep (idle) they're closed, so no glow.
            let glow: NSColor? = model.isJustFinished(s) ? .controlAccentColor
                : [.needsInput, .running, .stale, .unknown].contains(state) ? state.nsColor : nil
            return .init(name: s.projectName, detail: detail, agent: s.agent, glow: glow)
        }
    }

    /// Local dev servers by project folder, every 20 s while pets are on (editor helpers and Docker left out).
    private func scanPorts() async {
        let known = model.portProjects
        let snapshot = await Task.detached(priority: .utility) { PortScanner.native(projects: known) }.value
        var best: [String: PortEndpoint] = [:]
        for e in snapshot.endpoints where e.source == .local && e.transport == .tcp {
            guard let path = e.project?.path else { continue }
            if e.port < best[path]?.port ?? .max { best[path] = e }
        }
        portsByProject = best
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
        var reduceMotion = false
        var scale: CGFloat = 1
    }

    weak var controller: DeskPetsController?
    var scene = Scene() { didSet { needsDisplay = true } }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func houseX(_ p: DeskPet) -> Double { p.slot + 18 }

    static func tint(_ agent: AgentKind) -> NSColor {
        switch agent {
        case .claude: NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case .codex: NSColor(red: 0.30, green: 0.56, blue: 0.98, alpha: 1)
        case .chatgpt: NSColor(white: 0.45, alpha: 1)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let g = DeskPetsController.ground
        ctx.scaleBy(x: scene.scale, y: scene.scale) // everything below is in Small-size units
        // Houses first, so a pet walking past is drawn in front.
        for p in scene.pets {
            guard let home = scene.homes[p.id] else { continue }
            ctx.saveGState()
            ctx.setAlpha(p.presence * (scene.fades[p.id] ?? 1))
            drawHouse(at: Self.houseX(p), ground: g, port: home.port, highlighted: scene.hovered == .house(p.id))
            ctx.restoreGState()
        }
        for p in scene.pets {
            ctx.saveGState()
            ctx.setAlpha(p.presence * (scene.fades[p.id] ?? 1))
            drawPet(p, ground: g)
            ctx.restoreGState()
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
                drawLabel(":\(e.port) · \(process) · \(e.title) · \(action)", above: Self.houseX(p), y: g + 48)
            }
        case nil: break
        }
    }

    private func drawHouse(at x: Double, ground g: CGFloat, port: UInt16, highlighted: Bool) {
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
        // The port on a small sign above the roof, so it reads on any background.
        let label = NSAttributedString(string: ":\(port)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: NSColor(white: 0.2, alpha: 1),
        ])
        let ls = label.size()
        let sign = NSRect(x: x - ls.width / 2 - 4, y: g + 34, width: ls.width + 8, height: ls.height + 2)
        let signPath = NSBezierPath(roundedRect: sign, xRadius: 3, yRadius: 3)
        NSColor(white: 0.97, alpha: 1).setFill(); signPath.fill()
        stroke.setStroke(); signPath.lineWidth = 1; signPath.stroke()
        label.draw(at: NSPoint(x: sign.minX + 4, y: sign.minY + 1))
    }

    private func drawPet(_ p: DeskPet, ground g: CGFloat) {
        guard let info = scene.info[p.id] else { return }
        let color = Self.tint(info.agent)
        let rm = scene.reduceMotion
        let x = CGFloat(p.x + DeskPetWorld.shiver(p, reduceMotion: rm)), f = CGFloat(p.facing)
        let hop = CGFloat(DeskPetWorld.hop(p, reduceMotion: rm))
        let lift = hop * 9
        let bloat = CGFloat(DeskPetWorld.bloat(p.fullness))
        let shape = DeskPetWorld.shape(p, reduceMotion: rm)
        let pose = DeskPetWorld.pressPose(p, reduceMotion: rm)
        let squish = CGFloat(pose?.squish ?? 0)
        let bw = 24 * CGFloat(shape.width), bh = 20 * CGFloat(shape.height)
        let floating = p.isFloating
        let legLength = floating ? 0 : 4 * (1 - bloat * 0.5) * (1 - squish)
        let by = g + legLength + lift          // bottom of the body
        let top = by + 2 + bh

        // Shadow: smaller and fainter the higher it is.
        NSColor.black.withAlphaComponent(max(0.05, 0.16 - lift * 0.009)).setFill()
        let sw = max(10, bw * 0.92 - lift * 1.2)
        NSBezierPath(ovalIn: NSRect(x: x - sw / 2, y: g - 2, width: sw, height: 4)).fill()

        // Legs: walking, standing, or dangling under a floating balloon.
        let legs = NSBezierPath()
        let spread = 5 + bloat * 4
        if floating {
            let sway = rm ? 0 : CGFloat(sin(p.clock * 2.2)) * 1.6
            for side in [CGFloat(-1), 1] {
                let lx = x + side * spread * 0.8
                legs.move(to: NSPoint(x: lx, y: by + 4))
                legs.curve(to: NSPoint(x: lx + sway * side, y: by - 6),
                           controlPoint1: NSPoint(x: lx, y: by), controlPoint2: NSPoint(x: lx + sway, y: by - 3))
            }
        } else {
            let swing = p.isWalking && !rm ? CGFloat(sin(p.clock * 12)) * 3.5 * (1 - bloat * 0.5) : 0
            legs.move(to: NSPoint(x: x - spread, y: by + 5)); legs.line(to: NSPoint(x: x - spread + swing, y: g + lift * 0.4))
            legs.move(to: NSPoint(x: x + spread, y: by + 5)); legs.line(to: NSPoint(x: x + spread - swing, y: g + lift * 0.4))
        }
        legs.lineWidth = 3; legs.lineCapStyle = .round
        color.setStroke(); legs.stroke()

        // Body, with a shine that grows as it stretches.
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - bw / 2, y: by + 2, width: bw, height: bh)).fill()
        color.blended(withFraction: 0.3 + bloat * 0.35, of: .white)?.withAlphaComponent(0.5 + bloat * 0.3).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - bw * 0.32, y: by + 2 + bh * 0.6, width: bw * (0.36 + bloat * 0.1),
                                    height: bh * (0.22 + bloat * 0.06))).fill()

        // Nearly bursting: strain marks on its sides.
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
            NSColor.white.setStroke(); strain.lineWidth = 3; strain.stroke()   // halo, so it shows on dark and light
            NSColor(white: 0.25, alpha: 1).setStroke(); strain.lineWidth = 1.3; strain.stroke()
        }

        // Eyes. Asleep: closed. The press coming down: looking up at it, then squeezed shut ("> <") when it lands.
        let ey = by + 2 + bh * 0.55
        let ew = CGFloat(min(shape.width, 1.7))
        let eyes = [x - 4.5 * ew + f * 1.5, x + 4.5 * ew + f * 1.5]
        if let glow = info.glow, !p.isAsleep {
            // A soft glow around each eye in its menu bar dot's color. It lightens what's under it (rather than
            // tinting it), so it shows even when the glow and the body are the same hue; a touch brighter mid-hop.
            let strength = 0.55 + 0.25 * min(1, hop)
            for ex in eyes { drawGlow(at: NSPoint(x: ex, y: ey), radius: 7.5, color: glow, alpha: strength) }
        }
        if p.isAsleep {
            let lids = NSBezierPath()
            for ex in eyes { lids.move(to: NSPoint(x: ex - 2.5, y: ey)); lids.line(to: NSPoint(x: ex + 2.5, y: ey)) }
            lids.lineWidth = 1.5; lids.lineCapStyle = .round
            NSColor.white.withAlphaComponent(0.9).setStroke(); lids.stroke()
        } else if squish > 0.15 || bloat > CGFloat(DeskPetWorld.shakeAt) && DeskPetWorld.shiver(p, reduceMotion: rm) != 0 {
            let squint = NSBezierPath()
            squint.move(to: NSPoint(x: eyes[0] - 2.5, y: ey + 2.5)); squint.line(to: NSPoint(x: eyes[0] + 2, y: ey))
            squint.line(to: NSPoint(x: eyes[0] - 2.5, y: ey - 2.5))
            squint.move(to: NSPoint(x: eyes[1] + 2.5, y: ey + 2.5)); squint.line(to: NSPoint(x: eyes[1] - 2, y: ey))
            squint.line(to: NSPoint(x: eyes[1] + 2.5, y: ey - 2.5))
            squint.lineWidth = 1.6; squint.lineCapStyle = .round; squint.lineJoinStyle = .round
            NSColor.white.setStroke(); squint.stroke()
        } else {
            let lookUp: CGFloat = pose != nil ? 1.3 : 0
            for ex in eyes {
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: ex - 3, y: ey - 3, width: 6, height: 6)).fill()
                let c = NSPoint(x: ex + (pose == nil ? f * 0.8 : 0), y: ey + lookUp)
                if let glow = info.glow {
                    // A colored iris in its state color, with a dark pupil and a catchlight.
                    glow.withAlphaComponent(1).setFill()
                    NSBezierPath(ovalIn: NSRect(x: c.x - 2.1, y: c.y - 2.1, width: 4.2, height: 4.2)).fill()
                    NSColor(white: 0.08, alpha: 1).setFill()
                    NSBezierPath(ovalIn: NSRect(x: c.x - 1, y: c.y - 1, width: 2, height: 2)).fill()
                    NSColor.white.setFill()
                    NSBezierPath(ovalIn: NSRect(x: c.x + 0.3, y: c.y + 0.5, width: 1.1, height: 1.1)).fill()
                } else {
                    NSColor(white: 0.1, alpha: 1).setFill()
                    NSBezierPath(ovalIn: NSRect(x: c.x - 1.3, y: c.y - 1.3, width: 2.6, height: 2.6)).fill()
                }
            }
        }

        // Puffed cheeks as it fills, and a sweat drop when it's nearly full.
        if bloat > 0.3 {
            NSColor.systemPink.withAlphaComponent(0.4 * min(1, (bloat - 0.3) / 0.4)).setFill()
            for ex in eyes {
                let cx = ex + (ex < x ? -3.5 : 3.5)
                NSBezierPath(ovalIn: NSRect(x: cx - 3.5, y: ey - 7.5, width: 7, height: 4)).fill()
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

        // The compactor: a hazard-striped plate on a piston, stomping down; air bursts out the sides.
        if let pose {
            let plateW = max(bw + 14, 38), plateH: CGFloat = 8
            let unsquishedTop = by + 2 + 20 * CGFloat(1 + 0.85 * DeskPetWorld.bloat(p.fullness))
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
            if squish > 0.3 {
                for side in [CGFloat(-1), 1] {
                    for k in 0..<3 {
                        let t = CGFloat(k) / 3
                        let r = 2.5 + squish * 2.5 - t
                        let px = x + side * (bw / 2 + 4 + squish * 10 + t * 8)
                        let py = by + 3 + t * 5
                        let puff = NSBezierPath(ovalIn: NSRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
                        NSColor.white.withAlphaComponent(0.85 * squish * (1 - t * 0.5)).setFill()
                        puff.fill()
                        NSColor(white: 0.45, alpha: 0.7 * squish * (1 - t * 0.5)).setStroke() // shows on white too
                        puff.lineWidth = 0.8; puff.stroke()
                    }
                }
            }
        }

        // After the press lets go: the compacted summary pops out as a little cube and lands on its head (its
        // new box, if it's working) or beside it.
        let releasing = p.sincePress < DeskPetWorld.releaseLength && !rm
        if releasing {
            let t = CGFloat(p.sincePress / DeskPetWorld.releaseLength)
            let onHead = p.mood == .working
            let endX = onHead ? x : x + bw / 2 + 9, endY = onHead ? top : g
            let cx = x + (endX - x) * t
            let cy = top + 6 + (endY - top - 6) * t + 34 * t * (1 - t) * 4 * 0.5
            let cube = NSRect(x: cx - 5, y: cy, width: 10, height: 9)
            NSColor(red: 0.79, green: 0.61, blue: 0.38, alpha: 1).setFill()
            NSBezierPath(roundedRect: cube, xRadius: 1.5, yRadius: 1.5).fill()
            NSColor(red: 0.55, green: 0.41, blue: 0.24, alpha: 1).setStroke()
            let tape = NSBezierPath(); tape.move(to: NSPoint(x: cube.midX, y: cube.minY)); tape.line(to: NSPoint(x: cube.midX, y: cube.maxY))
            tape.lineWidth = 1; tape.stroke()
        }

        switch p.mood {
        case .working where pose == nil && !releasing && !floating:
            // Carrying a box.
            let box = NSRect(x: x - 6, y: top, width: 12, height: 9)
            NSColor(red: 0.79, green: 0.61, blue: 0.38, alpha: 1).setFill()
            NSBezierPath(roundedRect: box, xRadius: 1.5, yRadius: 1.5).fill()
            NSColor(red: 0.55, green: 0.41, blue: 0.24, alpha: 1).setStroke()
            let tape = NSBezierPath(); tape.move(to: NSPoint(x: x, y: box.minY)); tape.line(to: NSPoint(x: x, y: box.maxY))
            tape.lineWidth = 1; tape.stroke()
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

    private func drawGlow(at c: NSPoint, radius r: CGFloat, color: NSColor, alpha: CGFloat) {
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
    /// `AgentHUD --snapshot-pets <file.png>`: every pet state, at 2x, on a white window and a dark one, in light
    /// and dark mode, so contrast can be checked by eye (live pets are hidden from screenshots).
    @MainActor
    static func renderSheet(to path: String) {
        func pet(_ want: DeskPetWorld.Want, slot: Int, _ setUp: (inout DeskPetWorld) -> Void) -> DeskPet? {
            var w = DeskPetWorld(stage: Double(slot) * 90...Double(slot) * 90 + 90, seed: 4)
            w.sync([want])
            setUp(&w)
            return w.pets.first
        }
        func steps(_ w: inout DeskPetWorld, _ seconds: Double) {
            for _ in 0..<Int(seconds * 60) { w.step(dt: 1.0 / 60) }
        }
        let green = NSColor.systemGreen, orange = NSColor.systemOrange, blue = NSColor.controlAccentColor
        let cases: [(String, DeskPetWorld.Want, NSColor?, AgentKind, (inout DeskPetWorld) -> Void)] = [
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
        var pets: [DeskPet] = [], info: [String: Info] = [:]
        for (i, c) in cases.enumerated() {
            guard let p = pet(c.1, slot: i, c.4) else { continue }
            pets.append(p)
            info[p.id] = Info(name: c.0, detail: "", agent: c.3, glow: c.2)
        }
        let home = PortEndpoint(bindings: [PortBinding(address: "127.0.0.1", port: 3000)],
                                project: PortProject(name: "web-app", path: "/tmp/web-app", evidence: "sample"))
        let scale: CGFloat = 2
        let rowSize = NSSize(width: CGFloat(cases.count) * 90 * scale, height: DeskPetsController.height * scale)
        let rows: [(String, NSColor, NSAppearance.Name)] = [
            ("white window · light mode", .white, .aqua),
            ("white window · dark mode", .white, .darkAqua),
            ("dark window · dark mode", NSColor(white: 0.12, alpha: 1), .darkAqua),
            ("dark window · light mode", NSColor(white: 0.12, alpha: 1), .aqua),
        ]
        let labelH: CGFloat = 22
        let sheet = NSImage(size: NSSize(width: rowSize.width, height: (rowSize.height + labelH) * CGFloat(rows.count)))
        sheet.lockFocus()
        for (r, row) in rows.enumerated() {
            let y = sheet.size.height - CGFloat(r + 1) * (rowSize.height + labelH)
            row.1.setFill()
            NSRect(x: 0, y: y, width: rowSize.width, height: rowSize.height).fill()
            NSColor(white: 0.5, alpha: 1).setFill()
            NSRect(x: 0, y: y + rowSize.height, width: rowSize.width, height: labelH).fill()
            NSAttributedString(string: row.0, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                           .foregroundColor: NSColor.white])
                .draw(at: NSPoint(x: 8, y: y + rowSize.height + 3))
            let view = DeskPetsView(frame: NSRect(origin: .zero, size: rowSize))
            view.appearance = NSAppearance(named: row.2)
            view.scene = Scene(pets: pets, fades: [:], hovered: nil, info: info, homes: ["asleep": home],
                               reduceMotion: false, scale: scale)
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: rowSize)
            image.addRepresentation(rep)
            image.draw(in: NSRect(x: 0, y: y, width: rowSize.width, height: rowSize.height))
        }
        sheet.unlockFocus()
        guard let tiff = sheet.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }
}
