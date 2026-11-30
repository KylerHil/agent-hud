import Foundation

/// What a desk pet is doing, from its session's state.
public enum DeskPetMood: Equatable, Sendable {
    /// Running: strolls a little around its spot, carrying a box, resting more than it walks.
    case working
    /// Needs input: stands still and hops now and then, with a "!" over its head.
    case needsYou
    /// Just finished a turn: a short happy wiggle.
    case finished
    /// Idle, stale or seen: walks home and sleeps.
    case idle
}

/// One creature walking along the bottom of the screen for one session.
public struct DeskPet: Identifiable, Equatable, Sendable {
    public let id: String
    public internal(set) var mood: DeskPetMood
    /// Horizontal position in the pets' window, in points.
    public internal(set) var x: Double
    /// +1 facing right, -1 facing left.
    public internal(set) var facing: Double = 1
    /// Where it's walking to; nil while standing.
    public internal(set) var target: Double?
    /// Seconds left standing before the next stroll (working only).
    public internal(set) var rest: Double = 0
    /// Seconds since its mood last changed: drives hops, legs and sparkles.
    public internal(set) var clock: Double = 0
    /// Its own spot on the stage, where it wanders around and sleeps.
    public internal(set) var slot: Double = 0
    /// 0…1: fades in when its session appears and out when it goes.
    public internal(set) var presence: Double = 0
    public internal(set) var leaving = false
    /// How full its context is, 0…1, as drawn (eases toward `fullnessGoal`). Past ~55% the pet starts to swell.
    public internal(set) var fullness: Double = 0
    public internal(set) var fullnessGoal: Double = 0
    /// Compacting its conversation right now (the session says so).
    public internal(set) var compacting = false
    /// The trash compactor squishing it, while it compacts and for a moment after.
    public internal(set) var press: Press?
    /// Seconds since the press let go (drives the spring back, the summary cube and the sparkle).
    public internal(set) var sincePress: Double = .infinity

    /// A compaction, shown as a press stomping on the pet.
    public struct Press: Equatable, Sendable {
        /// Seconds since the press started.
        public internal(set) var clock: Double = 0
        /// When it lets go (seconds on `clock`); nil while the compaction is still running.
        public internal(set) var endAt: Double?
        /// Fullness to squeeze from and down to.
        var from: Double
        var to: Double
        /// Squishes so far, and how many were done / are left when the compaction finished.
        var squishes = 0
        var finalBase = 0
        var finalTotal = 1
    }

    /// Its running subagents, as little ones that follow it around.
    public internal(set) var kids: [Kid] = []
    /// 0…1: how far it has ducked below the edge for the pointer (`.duck`).
    public internal(set) var duck: Double = 0
    /// Stepped aside for the pointer (`.aside`); walks back to its spot once the pointer moves on.
    public internal(set) var dodging = false
    var displaced = false
    /// Its house (when its project has a dev server) follows the same pointer rule: slid aside, or ducked.
    public internal(set) var houseShift: Double = 0
    public internal(set) var houseDuck: Double = 0
    var houseSliding = false
    /// Where its house stands: just right of its spot, plus any step aside.
    public var houseX: Double { slot + DeskPetWorld.houseOffset + houseShift }

    /// A subagent, following its pet.
    public struct Kid: Identifiable, Equatable, Sendable {
        public let id: String
        public internal(set) var label: String
        public internal(set) var x: Double
        public internal(set) var presence: Double = 0
        var leaving = false
    }

    public var isWalking: Bool { target != nil }
    public var isAsleep: Bool { mood == .idle && target == nil && press == nil }
    public var isPressed: Bool { press != nil }
    /// Nearly full: floats off the ground like a balloon.
    public var isFloating: Bool { press == nil && DeskPetWorld.bloat(fullness) > DeskPetWorld.floatAt }
}

/// The pets and how they move: a plain value stepped by the app's timer, so it's testable without a window.
/// Movement is deliberately calm: slow walks, long rests, and one short hop every few seconds when it needs you.
public struct DeskPetWorld: Sendable {
    public static let maxSpacing = 120.0
    public static let walkSpeed = 24.0
    public static let homeSpeed = 40.0
    public static let hopEvery = 2.8
    public static let hopLength = 0.42
    public static let fadeRate = 3.0
    /// One stomp of the compactor: down, squish, up, pause.
    public static let stompLength = 1.4
    /// Stomps played when the compaction's end arrives without its start (hooks without PreCompact).
    public static let quickStomps = 1
    /// After the press lets go: the spring back and the summary cube landing.
    public static let releaseLength = 1.4
    /// Bloat past which a pet floats like a balloon (~84% full), and its highest float.
    public static let floatAt = 0.65
    public static let floatHeight = 8.0
    /// How a nearly bursting pet trembles: one short shake every `shakeEvery` seconds.
    public static let shakeAt = 0.85
    public static let shakeEvery = 3.0
    public static let shakeLength = 0.7

    /// One session that should have a pet.
    public struct Want: Sendable {
        public var id: String
        public var mood: DeskPetMood
        public var fullness: Double
        public var compacting: Bool
        /// Running subagents: id → label (its type, e.g. "Explore").
        public var kids: [String: String]
        public init(id: String, mood: DeskPetMood, fullness: Double = 0, compacting: Bool = false,
                    kids: [String: String] = [:]) {
            self.id = id; self.mood = mood; self.fullness = fullness; self.compacting = compacting; self.kids = kids
        }
    }

    /// What a pet does when the pointer comes near it (the app fades it for `.fade`).
    public enum PointerMode: String, Sendable, CaseIterable { case fade, aside, duck }

    /// Idle pets sleep together in one heap at the right end instead of each by its own spot.
    public var napPile = false
    public var pointerMode: PointerMode = .fade
    /// Where the pointer is along the stage, when it's down by the pets; nil when it's elsewhere.
    public var pointer: Double?
    public static let maxKids = 3
    public static let kidGap = 14.0
    /// How close the pointer has to be for a pet to step aside or duck, and how far it steps.
    public static let pointerReach = 30.0
    public static let stepAside = 44.0
    /// How far right of a pet's spot its house stands.
    public static let houseOffset = 18.0

    /// The stretch of the window pets live in.
    public var stage: ClosedRange<Double> { didSet { if stage != oldValue { layOut() } } }
    public private(set) var pets: [DeskPet] = []
    private var rng: SplitMix

    public init(stage: ClosedRange<Double>, seed: UInt64 = UInt64(Date().timeIntervalSince1970)) {
        self.stage = stage
        rng = SplitMix(seed: seed)
    }

    /// Distance between neighbours' spots.
    public var spacing: Double {
        let n = pets.filter { !$0.leaving }.count
        return n == 0 ? Self.maxSpacing : min(Self.maxSpacing, (stage.upperBound - stage.lowerBound) / Double(n))
    }

    /// How far a working pet strays from its spot.
    var wanderRange: Double { spacing * 0.35 }

    /// Where a sleeping pet lies: just left of its spot (a house, if it has one, sits right of it).
    public static func bed(_ slot: Double) -> Double { slot - 10 }

    /// 0 until context is ~55% full, then up to 1 when it's full: how swollen the pet looks.
    public static func bloat(_ fullness: Double) -> Double { max(0, min(1, (fullness - 0.55) / 0.45)) }

    public mutating func sync(_ wanted: [(id: String, mood: DeskPetMood)]) {
        sync(wanted.map { Want(id: $0.id, mood: $0.mood) })
    }

    /// Matches the pets to the sessions that should have one, in a stable order (first seen, first placed), so a
    /// state change never sends pets running across the screen to new spots.
    public mutating func sync(_ wanted: [Want]) {
        let ids = Set(wanted.map(\.id))
        var finished: [String] = []
        for i in pets.indices where !ids.contains(pets[i].id) { pets[i].leaving = true }
        for w in wanted {
            if let i = pets.firstIndex(where: { $0.id == w.id }) {
                var pet = pets[i]
                pet.leaving = false
                if pet.mood != w.mood { setMood(&pet, w.mood) }
                pet.fullnessGoal = w.fullness
                Self.syncKids(&pet, w.kids)
                if pet.compacting != w.compacting {
                    if !w.compacting && pet.press != nil { finished.append(pet.id) }
                    pet.compacting = w.compacting
                    pet.target = nil
                    if w.compacting && pet.press == nil {
                        pet.press = DeskPet.Press(from: pet.fullness, to: max(0.2, pet.fullness * 0.8))
                    }
                }
                pets[i] = pet
            } else {
                var pet = DeskPet(id: w.id, mood: w.mood, x: 0)
                setMood(&pet, w.mood)
                pet.fullness = w.fullness
                pet.fullnessGoal = w.fullness
                pet.compacting = w.compacting
                Self.syncKids(&pet, w.kids)
                if w.compacting { pet.press = DeskPet.Press(from: w.fullness, to: max(0.2, w.fullness * 0.8)) }
                pets.append(pet)
            }
        }
        layOut()
        // The session stopped compacting: the press finishes up even if the end itself was never reported.
        for id in finished { compacted(id) }
        // New pets start in place: on their bed if idle, else on their spot.
        for i in pets.indices where pets[i].presence == 0 && !pets[i].leaving {
            pets[i].x = pets[i].mood == .idle ? Self.bed(pets[i].slot) : pets[i].slot
        }
    }

    /// New kids appear beside their pet; finished ones fade out. At most `maxKids`, oldest first.
    static func syncKids(_ pet: inout DeskPet, _ wanted: [String: String]) {
        let ids = Array(wanted.keys.sorted().prefix(maxKids))
        for i in pet.kids.indices { pet.kids[i].leaving = !ids.contains(pet.kids[i].id) }
        for id in ids {
            if let i = pet.kids.firstIndex(where: { $0.id == id }) {
                pet.kids[i].leaving = false
                pet.kids[i].label = wanted[id] ?? ""
            } else {
                pet.kids.append(DeskPet.Kid(id: id, label: wanted[id] ?? "", x: pet.x - pet.facing * 10))
            }
        }
    }

    /// Where the k-th kid trots: behind its pet, in a line.
    public static func kidSpot(_ p: DeskPet, _ k: Int) -> Double { p.x - p.facing * (22 + kidGap * Double(k)) }

    /// `kidSpot`, kept on the stage.
    func kidGoal(_ p: DeskPet, _ k: Int) -> Double { min(stage.upperBound, max(stage.lowerBound, Self.kidSpot(p, k))) }

    /// The compaction finished: the press finishes its stomp (or, if its start was never seen, stomps a few
    /// times), squeezing the pet down to its new size, then lets go.
    public mutating func compacted(_ id: String) {
        guard let i = pets.firstIndex(where: { $0.id == id }) else { return }
        var p = pets[i]
        if p.press?.endAt != nil { return } // already finishing
        p.compacting = false
        p.target = nil
        p.fullnessGoal = min(p.fullnessGoal, 0.2)
        let L = Self.stompLength
        var press = p.press ?? DeskPet.Press(from: max(p.fullness, 0.8), to: p.fullnessGoal)
        let n = Int(press.clock / L)
        let cycle = press.clock - Double(n) * L
        let last = p.press == nil ? Self.quickStomps - 1 : (cycle < 0.5 * L ? n : n + 1)
        press.endAt = Double(last) * L + 0.85 * L
        press.finalBase = press.squishes
        press.finalTotal = max(1, last + 1 - press.squishes)
        if p.press != nil { press.from = p.fullness }
        press.to = p.fullnessGoal
        p.press = press
        pets[i] = p
    }

    private mutating func setMood(_ pet: inout DeskPet, _ mood: DeskPetMood) {
        pet.mood = mood
        pet.clock = 0
        pet.target = nil
        pet.rest = mood == .working ? rng.next(in: 0.6...2.0) : 0
    }

    /// Spots packed against the right end of the stage, `spacing` apart.
    private mutating func layOut() {
        let s = spacing
        let staying = pets.indices.filter { !pets[$0].leaving }
        for (k, i) in staying.enumerated() {
            pets[i].slot = stage.upperBound - (Double(staying.count - k) - 0.5) * s
        }
    }

    /// Advances everyone by `dt` seconds. With `reduceMotion`, pets don't walk, hop or zip; they just stand (or
    /// sleep) on their spot, and still swell and shrink with their context.
    public mutating func step(dt: Double, reduceMotion: Bool = false) {
        // In a nap pile, idle pets lie side by side at the right end, in pet order.
        var pileBeds: [String: Double] = [:]
        if napPile {
            let sleepers = pets.filter { $0.mood == .idle && !$0.leaving }
            for (k, p) in sleepers.enumerated() { pileBeds[p.id] = stage.upperBound - 18 - Double(k) * 12 }
        }
        for i in pets.indices {
            var p = pets[i]
            stepKids(&p, dt)
            stepHouse(&p, dt, reduceMotion: reduceMotion)
            // The pointer: duck below the edge, or step aside and come back after.
            let near = pointer.map { abs($0 - p.x) < Self.pointerReach } ?? false
            let duckGoal = pointerMode == .duck && near && !reduceMotion ? 1.0 : 0.0
            p.duck = duckGoal > p.duck ? min(1, p.duck + dt * 5) : max(0, p.duck - dt * 4)
            if pointerMode == .aside, p.press == nil, !reduceMotion, let ptr = pointer,
               near || p.dodging && abs(ptr - p.x) < Self.stepAside - 0.5 {
                let side: Double = p.x >= ptr ? 1 : -1
                var goal = ptr + side * Self.stepAside
                if goal > stage.upperBound - 10 || goal < stage.lowerBound + 10 { goal = ptr - side * Self.stepAside }
                p.dodging = true; p.displaced = true
                p.clock += dt
                p.presence = min(1, p.presence + dt * Self.fadeRate)
                p.target = goal
                if walk(&p, to: goal, speed: 110, dt: dt) { p.target = nil }
                pets[i] = p
                continue
            }
            if p.dodging { p.dodging = false; p.target = nil }
            p.clock += dt
            let goal = p.leaving ? 0.0 : 1.0
            p.presence = goal > p.presence ? min(goal, p.presence + dt * Self.fadeRate)
                                           : max(goal, p.presence - dt * Self.fadeRate)
            if p.press != nil {
                stepPress(&p, dt)
                pets[i] = p
                continue
            }
            p.sincePress += dt
            // Swell or shrink slowly toward the real number, never in jumps.
            let rate = 0.25 * dt
            p.fullness = p.fullnessGoal > p.fullness ? min(p.fullnessGoal, p.fullness + rate)
                                                     : max(p.fullnessGoal, p.fullness - rate)
            // Full pets waddle.
            let slow = 1 - 0.45 * Self.bloat(p.fullness)
            if p.isFloating && p.mood == .working { // balloons bob in place instead of strolling
                p.target = nil
                pets[i] = p
                continue
            }
            switch p.mood {
            case .working:
                if reduceMotion {
                    p.target = nil; p.x = p.slot
                } else if let t = p.target {
                    if walk(&p, to: t, speed: Self.walkSpeed * slow, dt: dt) {
                        p.target = nil
                        p.rest = rng.next(in: 2.0...6.0)
                    }
                } else {
                    p.rest -= dt
                    if p.rest <= 0 {
                        let r = wanderRange
                        p.target = min(stage.upperBound, max(stage.lowerBound, p.slot + rng.next(in: -r...r)))
                    }
                }
            case .needsYou, .finished:
                p.target = nil
                // Back to its spot, but only once the pointer has left it (else it would bounce in and out).
                if p.displaced && !reduceMotion && (pointer.map { abs($0 - p.slot) > Self.pointerReach + 6 } ?? true) {
                    if walk(&p, to: p.slot, speed: Self.homeSpeed, dt: dt) { p.displaced = false } else { p.target = p.slot }
                }
            case .idle:
                let bed = pileBeds[p.id] ?? Self.bed(p.slot)
                if reduceMotion || abs(p.x - bed) < 0.5 {
                    p.x = bed; p.target = nil
                } else {
                    p.target = bed
                    if walk(&p, to: bed, speed: Self.homeSpeed * slow, dt: dt) { p.target = nil }
                }
            }
            pets[i] = p
        }
        pets.removeAll { $0.leaving && $0.presence <= 0 }
    }

    /// Kids trot to their spot behind their pet, fade in and out.
    private func stepKids(_ p: inout DeskPet, _ dt: Double) {
        guard !p.kids.isEmpty else { return }
        var k = 0
        for i in p.kids.indices {
            var kid = p.kids[i]
            kid.presence = kid.leaving ? max(0, kid.presence - dt * Self.fadeRate) : min(1, kid.presence + dt * Self.fadeRate)
            let goal = kidGoal(p, k)
            let d = goal - kid.x
            let speed = max(30, abs(d) * 3)
            kid.x = abs(d) <= speed * dt ? goal : kid.x + (d > 0 ? 1 : -1) * speed * dt
            if !kid.leaving { k += 1 }
            p.kids[i] = kid
        }
        p.kids.removeAll { $0.leaving && $0.presence <= 0 }
    }

    /// Advances the compactor. Each squish makes the pet a bit smaller: while the compaction runs, a quarter of
    /// the way toward `to` each time; once it's done, evenly down to its new size by the last squish.
    private func stepPress(_ p: inout DeskPet, _ dt: Double) {
        guard var press = p.press else { return }
        press.clock += dt
        let L = Self.stompLength
        let n = Int(press.clock / L)
        let done = n + (press.clock - Double(n) * L >= 0.5 * L ? 1 : 0)
        while press.squishes < done {
            press.squishes += 1
            if press.endAt != nil {
                let k = Double(press.squishes - press.finalBase) / Double(press.finalTotal)
                p.fullness = press.from + (press.to - press.from) * min(1, k)
            } else {
                p.fullness = max(press.to, p.fullness - (press.from - press.to) * 0.25)
            }
        }
        if let end = press.endAt, press.clock >= end {
            p.press = nil
            p.sincePress = 0
            p.fullness = press.to
            return
        }
        p.press = press
    }

    /// Moves toward `t`; true once there.
    /// The house can't walk, but it slides aside or ducks for the pointer just like its pet, and comes back after.
    private func stepHouse(_ p: inout DeskPet, _ dt: Double, reduceMotion: Bool) {
        let base = p.slot + Self.houseOffset
        let hx = base + p.houseShift
        let near = pointer.map { abs($0 - hx) < Self.pointerReach } ?? false
        let duckGoal = pointerMode == .duck && near && !reduceMotion ? 1.0 : 0.0
        p.houseDuck = duckGoal > p.houseDuck ? min(1, p.houseDuck + dt * 5) : max(0, p.houseDuck - dt * 4)
        var goal = p.houseShift
        if pointerMode == .aside, !reduceMotion, let ptr = pointer {
            let shifted = abs(p.houseShift) > 0.5
            if near || shifted && abs(ptr - hx) < Self.stepAside - 0.5 {
                let side: Double = hx >= ptr ? 1 : -1
                var x = ptr + side * Self.stepAside
                if x > stage.upperBound + 10 || x < stage.lowerBound - 10 { x = ptr - side * Self.stepAside }
                goal = x - base
            } else if abs(ptr - base) > Self.pointerReach + 6 {
                goal = 0 // back home, but only once the pointer has left the spot
            }
        } else {
            goal = 0
        }
        let move = 110 * dt
        p.houseShift = abs(goal - p.houseShift) <= move ? goal : p.houseShift + (goal > p.houseShift ? move : -move)
        p.houseSliding = p.houseShift != goal
    }

    private func walk(_ p: inout DeskPet, to t: Double, speed: Double, dt: Double) -> Bool {
        let d = t - p.x
        if abs(d) <= speed * dt { p.x = t; return true }
        p.facing = d > 0 ? 1 : -1
        p.x += p.facing * speed * dt
        return false
    }

    /// How far it's off the ground right now, in hops (one hop is ~9 points): ordinary hops, the spring back
    /// after the press lets go, and a balloon's float.
    public static func hop(_ p: DeskPet, reduceMotion: Bool = false) -> Double {
        guard !reduceMotion else { return 0 }
        if p.press != nil { return 0 }
        if p.sincePress < releaseLength {
            // Boing: a big bounce, then a little one.
            let t = p.sincePress / releaseLength
            return abs(sin(t * 2 * .pi)) * 1.3 * (1 - t)
        }
        if p.isFloating {
            let b = (bloat(p.fullness) - floatAt) / (1 - floatAt)
            return (b * floatHeight + sin(p.clock * 1.8) * 1.4) / 9
        }
        switch p.mood {
        case .needsYou:
            let c = p.clock.truncatingRemainder(dividingBy: hopEvery)
            return c < hopLength ? sin(c / hopLength * .pi) : 0
        case .finished:
            guard p.clock < 1.2 else { return 0 }
            return abs(sin(p.clock / 0.4 * .pi)) * 0.5
        default: return 0
        }
    }

    /// The compactor right now. `drop` 0 is parked high above the pet, 1 just touching its head, up to 1.5 fully
    /// squished; `squish` 0…1 is how flat the pet is. Nil when there's no press.
    public static func pressPose(_ p: DeskPet, reduceMotion: Bool = false) -> (drop: Double, squish: Double)? {
        guard let press = p.press else { return nil }
        if reduceMotion { return (1, 0.3) }
        let c = press.clock.truncatingRemainder(dividingBy: stompLength) / stompLength
        let drop: Double
        switch c {
        case ..<0.35: let t = c / 0.35; drop = 1.5 * t * t          // falls, faster and faster
        case ..<0.55: drop = 1.5                                     // squish
        case ..<0.85: let t = (c - 0.55) / 0.3; drop = 1.5 * (1 - t * (2 - t)) // lifts
        default: drop = 0                                            // waits up high
        }
        // The first stomp starts from out of sight, so the press slides in.
        return (drop, max(0, drop - 1) * 2)
    }

    /// The body's width and height multipliers right now: swollen by fullness (nearly round when full), flattened
    /// by the press, springing back after it, trembling now and then when nearly bursting.
    public static func shape(_ p: DeskPet, reduceMotion: Bool = false) -> (width: Double, height: Double) {
        let b = bloat(p.fullness)
        var w = 1 + 1.0 * b, h = 1 + 0.85 * b
        if let pose = pressPose(p, reduceMotion: reduceMotion) {
            w *= 1 + 0.45 * pose.squish; h *= 1 - 0.55 * pose.squish
            return (w, h)
        }
        guard !reduceMotion else { return (w, h) }
        if p.sincePress < releaseLength {
            let t = p.sincePress / releaseLength
            let spring = sin(t * 3 * .pi) * 0.22 * (1 - t)
            w *= 1 - spring; h *= 1 + spring
        } else if b > shakeAt {
            let c = p.clock.truncatingRemainder(dividingBy: shakeEvery)
            if c < shakeLength {
                let wob = sin(c * 46) * 0.05 * (1 - c / shakeLength)
                w *= 1 + wob; h *= 1 - wob
            }
        }
        return (w, h)
    }

    /// Side-to-side shiver while trembling, in points.
    public static func shiver(_ p: DeskPet, reduceMotion: Bool = false) -> Double {
        guard !reduceMotion, p.press == nil, bloat(p.fullness) > shakeAt else { return 0 }
        let c = p.clock.truncatingRemainder(dividingBy: shakeEvery)
        return c < shakeLength ? sin(c * 60) * 1.2 * (1 - c / shakeLength) : 0
    }

    /// Whether the next frame will look different: decides between a smooth frame rate and a slow idle one.
    public func isAnimating(reduceMotion: Bool = false) -> Bool {
        pets.contains { p in
            if p.presence < 1 && !p.leaving || p.leaving { return true }
            if p.isWalking || p.isPressed { return true }
            if p.duck > 0.001 && p.duck < 0.999 { return true }
            if p.houseDuck > 0.001 && p.houseDuck < 0.999 || p.houseSliding { return true }
            var k = 0
            for kid in p.kids {
                if kid.leaving || kid.presence < 1 { return true }
                if abs(kid.x - kidGoal(p, k)) > 0.5 { return true }
                k += 1
            }
            if abs(p.fullness - p.fullnessGoal) > 0.002 { return true }
            if reduceMotion { return false }
            if p.sincePress < Self.releaseLength + 0.6 { return true }
            if Self.bloat(p.fullness) > Self.shakeAt {
                let c = p.clock.truncatingRemainder(dividingBy: Self.shakeEvery)
                if c < Self.shakeLength + 0.05 || c > Self.shakeEvery - 0.3 { return true }
            }
            switch p.mood {
            case .needsYou:
                // Only during a hop, or just before one starts.
                let c = p.clock.truncatingRemainder(dividingBy: Self.hopEvery)
                return c < Self.hopLength + 0.05 || c > Self.hopEvery - 0.3
            case .finished: return p.clock < 3
            case .working:
                // Turning a page of its book: 0.5 s out of every 4.
                guard p.press == nil, !p.isFloating else { return false }
                let c = p.clock.truncatingRemainder(dividingBy: 4)
                return c < 0.55 || c > 3.9
            default: return false
            }
        }
    }

    /// A balloon bobbing: smooth enough at a gentler frame rate, so a nearly full session doesn't cost much.
    public func wantsGentleFrames(reduceMotion: Bool = false) -> Bool {
        !reduceMotion && pets.contains(where: \.isFloating)
    }
}

/// A small seedable generator, so tests can predict where pets stroll.
struct SplitMix: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + Double(next() >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
    }
}
