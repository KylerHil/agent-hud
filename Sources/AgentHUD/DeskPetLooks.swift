import AgentHUDCore
import AppKit

/// What desk pets look like. Every look shares the same states and extras (box, "!", z's, sparkles, the press, eye
/// glow); only the body and eyes differ.
enum DeskPetLook: String, CaseIterable {
    case blob, pixel, wisp, bot

    var name: String {
        switch self {
        case .blob: "Round Blob"
        case .pixel: "Pixel Critter"
        case .wisp: "Wisp"
        case .bot: "Tiny Bot"
        }
    }

    init(setting: String) { self = DeskPetLook(rawValue: setting) ?? .blob }
}

/// Where and how big a pet's body is this frame, in Small-size points.
struct DeskPetBody {
    var x: CGFloat
    /// Bottom of the body, and the ground.
    var by: CGFloat
    var ground: CGFloat
    var bw: CGFloat
    var bh: CGFloat
    var facing: CGFloat
    var color: NSColor
    var walking: Bool
    var floating: Bool
    var clock: Double
    /// Distance walked, which turns a bot's wheels.
    var odometer: Double

    var top: CGFloat { by + 2 + bh }
    /// Eye spacing grows with the body, up to a point.
    var eyeSpread: CGFloat { 4.5 * min(bw / 24, 1.7) }
}

enum DeskPetEyes {
    case open(lookUp: CGFloat, glance: CGFloat)
    case closed
    case squint
}

extension DeskPetsView {
    /// Draws the body and returns where its eyes are.
    func drawBody(_ look: DeskPetLook, _ b: DeskPetBody) -> [NSPoint] {
        switch look {
        case .blob: return drawBlob(b)
        case .pixel: return drawPixel(b)
        case .wisp: return drawWisp(b)
        case .bot: return drawBot(b)
        }
    }

    func drawEyes(_ look: DeskPetLook, _ eyes: [NSPoint], _ state: DeskPetEyes, glow: NSColor?, body b: DeskPetBody) {
        switch look {
        case .blob, .wisp: drawRoundEyes(eyes, state, glow: glow)
        case .pixel: drawPixelEyes(eyes, state, glow: glow, body: b)
        case .bot: drawVisorEyes(eyes, state, glow: glow)
        }
    }

    // MARK: Round blob

    private func drawBlob(_ b: DeskPetBody) -> [NSPoint] {
        let legs = NSBezierPath()
        let spread = 5 + (b.bw / 24 - 1) * 4
        if b.floating {
            let sway = CGFloat(sin(b.clock * 2.2)) * 1.6
            for side in [CGFloat(-1), 1] {
                let lx = b.x + side * spread * 0.8
                legs.move(to: NSPoint(x: lx, y: b.by + 4))
                legs.curve(to: NSPoint(x: lx + sway * side, y: b.by - 6),
                           controlPoint1: NSPoint(x: lx, y: b.by), controlPoint2: NSPoint(x: lx + sway, y: b.by - 3))
            }
        } else {
            let swing = b.walking ? CGFloat(sin(b.clock * 12)) * 3.5 : 0
            // Feet on the ground; mid-hop they trail a little below the body.
            let foot = b.ground + max(0, b.by - b.ground - 4) * 0.4
            legs.move(to: NSPoint(x: b.x - spread, y: b.by + 5)); legs.line(to: NSPoint(x: b.x - spread + swing, y: foot))
            legs.move(to: NSPoint(x: b.x + spread, y: b.by + 5)); legs.line(to: NSPoint(x: b.x + spread - swing, y: foot))
        }
        legs.lineWidth = 3; legs.lineCapStyle = .round
        b.color.setStroke(); legs.stroke()
        b.color.setFill()
        NSBezierPath(ovalIn: NSRect(x: b.x - b.bw / 2, y: b.by + 2, width: b.bw, height: b.bh)).fill()
        shine(b)
        let ey = b.by + 2 + b.bh * 0.55
        return [NSPoint(x: b.x - b.eyeSpread + b.facing * 1.5, y: ey), NSPoint(x: b.x + b.eyeSpread + b.facing * 1.5, y: ey)]
    }

    private func shine(_ b: DeskPetBody) {
        let swell = max(0, b.bw / 24 - 1)
        b.color.blended(withFraction: 0.3 + swell * 0.35, of: .white)?.withAlphaComponent(0.5 + swell * 0.3).setFill()
        NSBezierPath(ovalIn: NSRect(x: b.x - b.bw * 0.32, y: b.by + 2 + b.bh * 0.6, width: b.bw * (0.36 + swell * 0.1),
                                    height: b.bh * (0.22 + swell * 0.06))).fill()
    }

    private func drawRoundEyes(_ eyes: [NSPoint], _ state: DeskPetEyes, glow: NSColor?) {
        switch state {
        case .closed:
            let lids = NSBezierPath()
            for e in eyes { lids.move(to: NSPoint(x: e.x - 2.5, y: e.y)); lids.line(to: NSPoint(x: e.x + 2.5, y: e.y)) }
            lids.lineWidth = 1.5; lids.lineCapStyle = .round
            NSColor.white.withAlphaComponent(0.9).setStroke(); lids.stroke()
        case .squint:
            squint(eyes, size: 2.5, width: 1.6)
        case .open(let up, let glance):
            for e in eyes {
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: e.x - 3, y: e.y - 3, width: 6, height: 6)).fill()
                let c = NSPoint(x: e.x + glance, y: e.y + up)
                if let glow {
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
    }

    /// > <
    private func squint(_ eyes: [NSPoint], size s: CGFloat, width: CGFloat) {
        guard eyes.count == 2 else { return }
        let p = NSBezierPath()
        p.move(to: NSPoint(x: eyes[0].x - s, y: eyes[0].y + s)); p.line(to: NSPoint(x: eyes[0].x + s * 0.8, y: eyes[0].y))
        p.line(to: NSPoint(x: eyes[0].x - s, y: eyes[0].y - s))
        p.move(to: NSPoint(x: eyes[1].x + s, y: eyes[1].y + s)); p.line(to: NSPoint(x: eyes[1].x - s * 0.8, y: eyes[1].y))
        p.line(to: NSPoint(x: eyes[1].x + s, y: eyes[1].y - s))
        p.lineWidth = width; p.lineCapStyle = .round; p.lineJoinStyle = .round
        NSColor.white.setStroke(); p.stroke()
    }

    // MARK: Pixel critter

    private static let pixelRows = ["...bbbbbb...",
                                    "..bhhbbbbb..",
                                    ".bbbbbbbbbb.",
                                    ".bbbbbbbbbb.",
                                    ".bbbbbbbbbb.",
                                    ".bbbbbbbbbb.",
                                    ".bbbbbbbbbb.",
                                    "..bbbbbbbb.."]

    private func drawPixel(_ b: DeskPetBody) -> [NSPoint] {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return [] }
        ctx.saveGState()
        ctx.setShouldAntialias(false)
        let px = b.bw / 12, py = b.bh / 8, left = b.x - b.bw / 2
        let light = b.color.blended(withFraction: 0.35, of: .white) ?? b.color
        for (r, row) in Self.pixelRows.enumerated() {
            for (c, ch) in row.enumerated() where ch != "." {
                (ch == "h" ? light : b.color).setFill()
                NSRect(x: left + CGFloat(c) * px, y: b.top - CGFloat(r + 1) * py, width: px + 0.3, height: py + 0.3).fill()
            }
        }
        // Legs: two pixels wide; walking lifts them in turn.
        if !b.floating {
            let step = b.walking && Int(b.clock * 8) % 2 == 0
            for (k, col) in [3, 8].enumerated() {
                let lifted: CGFloat = b.walking && (k == 0) == step ? min(2, b.by + 2 - b.ground) : 0
                b.color.setFill()
                NSRect(x: left + CGFloat(col) * px, y: b.ground + lifted, width: px, height: max(0, b.by + 2 - b.ground - lifted)).fill()
            }
        } else {
            b.color.setFill()
            for col in [3, 8] { NSRect(x: left + CGFloat(col) * px, y: b.by - 3, width: px, height: 5).fill() }
        }
        ctx.restoreGState()
        let ey = b.top - 4 * py
        let shift: CGFloat = b.facing > 0 ? px * 0.5 : -px * 0.5
        return [NSPoint(x: left + 4 * px + shift, y: ey), NSPoint(x: left + 8 * px + shift, y: ey)]
    }

    private func drawPixelEyes(_ eyes: [NSPoint], _ state: DeskPetEyes, glow: NSColor?, body b: DeskPetBody) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setShouldAntialias(false)
        let px = b.bw / 12, py = b.bh / 8
        for e in eyes {
            let box = NSRect(x: e.x - px, y: e.y - py, width: px * 2, height: py * 2)
            switch state {
            case .closed:
                NSColor.white.setFill(); NSRect(x: box.minX, y: box.minY, width: box.width, height: py * 0.7).fill()
            case .squint:
                NSColor.white.setFill()
                NSRect(x: box.minX, y: box.midY - py * 0.35, width: box.width, height: py * 0.7).fill()
            case .open(let up, let glance):
                NSColor.white.setFill(); box.fill()
                let iris = NSRect(x: (glance >= 0 ? box.midX : box.minX), y: box.minY + (up > 0 ? py : 0), width: px, height: py)
                (glow?.withAlphaComponent(1) ?? NSColor(white: 0.1, alpha: 1)).setFill(); iris.fill()
            }
        }
        ctx.restoreGState()
    }

    // MARK: Wisp

    private func drawWisp(_ b: DeskPetBody) -> [NSPoint] {
        let left = b.x - b.bw / 2, right = b.x + b.bw / 2
        let bottom = b.by + 1, h = b.bh + 4
        let path = NSBezierPath()
        path.move(to: NSPoint(x: left, y: bottom))
        path.line(to: NSPoint(x: left, y: bottom + h * 0.45))
        path.curve(to: NSPoint(x: right, y: bottom + h * 0.45),
                   controlPoint1: NSPoint(x: left, y: bottom + h * 1.18), controlPoint2: NSPoint(x: right, y: bottom + h * 1.18))
        path.line(to: NSPoint(x: right, y: bottom))
        // A scalloped hem that ripples while it moves.
        let waves = 4, phase = b.walking ? CGFloat(b.clock * 8) : 0
        for k in 0..<waves {
            let x0 = right - b.bw * CGFloat(k) / CGFloat(waves), x1 = right - b.bw * CGFloat(k + 1) / CGFloat(waves)
            let dip = 3.2 + sin(phase + CGFloat(k)) * 0.8
            path.curve(to: NSPoint(x: x1, y: bottom), controlPoint1: NSPoint(x: x0 - 1, y: bottom - dip),
                       controlPoint2: NSPoint(x: x1 + 1, y: bottom - dip))
        }
        path.close()
        b.color.setFill(); path.fill()
        let tail = NSBezierPath()
        let tx = b.x - b.facing * b.bw / 2
        tail.move(to: NSPoint(x: tx, y: bottom + 3))
        tail.curve(to: NSPoint(x: tx - b.facing * 9, y: bottom + 10),
                   controlPoint1: NSPoint(x: tx - b.facing * 6, y: bottom + 1), controlPoint2: NSPoint(x: tx - b.facing * 9, y: bottom + 5))
        tail.lineWidth = 3; tail.lineCapStyle = .round
        b.color.withAlphaComponent(0.55).setStroke(); tail.stroke()
        shine(b)
        let ey = b.by + 2 + b.bh * 0.55
        return [NSPoint(x: b.x - b.eyeSpread + b.facing * 1.5, y: ey), NSPoint(x: b.x + b.eyeSpread + b.facing * 1.5, y: ey)]
    }

    // MARK: Tiny bot

    private func drawBot(_ b: DeskPetBody) -> [NSPoint] {
        // Wheels with spokes that turn as it rolls, and a chassis.
        let wheelR: CGFloat = 3.2
        let chassis = NSRect(x: b.x - b.bw * 0.36, y: b.ground + wheelR, width: b.bw * 0.72, height: max(2, b.by + 2 - b.ground - wheelR))
        NSColor(white: 0.32, alpha: 1).setFill()
        NSBezierPath(roundedRect: chassis, xRadius: 1.5, yRadius: 1.5).fill()
        let turn = CGFloat(b.odometer / Double(wheelR))
        for wx in [b.x - b.bw * 0.28, b.x + b.bw * 0.28] {
            let c = NSPoint(x: wx, y: b.ground + wheelR)
            NSColor(white: 0.17, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - wheelR, y: c.y - wheelR, width: wheelR * 2, height: wheelR * 2)).fill()
            let spoke = NSBezierPath()
            spoke.move(to: NSPoint(x: c.x - cos(turn) * wheelR * 0.7, y: c.y - sin(turn) * wheelR * 0.7))
            spoke.line(to: NSPoint(x: c.x + cos(turn) * wheelR * 0.7, y: c.y + sin(turn) * wheelR * 0.7))
            spoke.lineWidth = 1; NSColor(white: 0.55, alpha: 1).setStroke(); spoke.stroke()
        }
        // Head.
        let head = NSRect(x: b.x - b.bw / 2, y: b.by + 2, width: b.bw, height: b.bh)
        b.color.setFill()
        NSBezierPath(roundedRect: head, xRadius: 4.5, yRadius: 4.5).fill()
        b.color.blended(withFraction: 0.35, of: .white)?.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: NSRect(x: head.minX + 3, y: head.maxY - 4.5, width: head.width * 0.45, height: 2),
                     xRadius: 1, yRadius: 1).fill()
        // Visor.
        let ey = b.by + 2 + b.bh * 0.5
        let visor = NSRect(x: b.x - b.bw * 0.34, y: ey - 3.4, width: b.bw * 0.68, height: 6.8)
        NSColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1).setFill()
        NSBezierPath(roundedRect: visor, xRadius: 3, yRadius: 3).fill()
        return [NSPoint(x: b.x - b.eyeSpread * 0.8 + b.facing, y: ey), NSPoint(x: b.x + b.eyeSpread * 0.8 + b.facing, y: ey)]
    }

    /// A bot's antenna, lit in its state color. Drawn after the props so a carried box doesn't hide it.
    func drawAntenna(_ b: DeskPetBody, light: NSColor?) {
        let ax = b.x - b.bw * 0.3
        let stalk = NSBezierPath()
        stalk.move(to: NSPoint(x: ax, y: b.top)); stalk.line(to: NSPoint(x: ax, y: b.top + 6))
        stalk.lineWidth = 1.6; NSColor(white: 0.38, alpha: 1).setStroke(); stalk.stroke()
        let c = NSPoint(x: ax, y: b.top + 8)
        if let light { drawGlow(at: c, radius: 6, color: light, alpha: 0.7) }
        (light?.withAlphaComponent(1) ?? NSColor(white: 0.55, alpha: 1)).setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 2.4, y: c.y - 2.4, width: 4.8, height: 4.8)).fill()
    }

    private func drawVisorEyes(_ eyes: [NSPoint], _ state: DeskPetEyes, glow: NSColor?) {
        switch state {
        case .closed:
            let lids = NSBezierPath()
            for e in eyes { lids.move(to: NSPoint(x: e.x - 1.8, y: e.y)); lids.line(to: NSPoint(x: e.x + 1.8, y: e.y)) }
            lids.lineWidth = 1.3; lids.lineCapStyle = .round
            NSColor(white: 0.6, alpha: 1).setStroke(); lids.stroke()
        case .squint:
            squint(eyes, size: 1.8, width: 1.3)
        case .open(let up, let glance):
            (glow?.withAlphaComponent(1) ?? NSColor(white: 0.85, alpha: 1)).setFill()
            for e in eyes {
                NSBezierPath(ovalIn: NSRect(x: e.x - 1.8 + glance * 0.5, y: e.y - 1.8 + up * 0.6, width: 3.6, height: 3.6)).fill()
            }
        }
    }
}
