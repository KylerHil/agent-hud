import XCTest
@testable import AgentHUDCore

final class DeskPetWorldTests: XCTestCase {
    private func world(_ pets: [(String, DeskPetMood)]) -> DeskPetWorld {
        var w = DeskPetWorld(stage: 0...1000, seed: 7)
        w.sync(pets.map { (id: $0.0, mood: $0.1) })
        return w
    }

    private func run(_ w: inout DeskPetWorld, seconds: Double, reduceMotion: Bool = false) {
        for _ in 0..<Int(seconds * 30) { w.step(dt: 1.0 / 30, reduceMotion: reduceMotion) }
    }

    func testSpotsPackAgainstTheRightInFirstSeenOrder() {
        let w = world([("a", .working), ("b", .idle), ("c", .needsYou)])
        XCTAssertEqual(w.pets.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(w.pets.map(\.slot), [700, 820, 940])
    }

    func testSpacingShrinksToFitTheStage() {
        var w = DeskPetWorld(stage: 0...300, seed: 1)
        w.sync((0..<6).map { (id: "s\($0)", mood: DeskPetMood.idle) })
        XCTAssertEqual(w.spacing, 50)
        XCTAssertTrue(w.pets.allSatisfy { (0...300).contains($0.slot) })
    }

    func testAStateChangeKeepsEveryPetsSpot() {
        var w = world([("a", .working), ("b", .working)])
        let before = w.pets.map(\.slot)
        w.sync([(id: "a", mood: .needsYou), (id: "b", mood: .idle)])
        XCTAssertEqual(w.pets.map(\.slot), before)
    }

    func testNewPetsFadeInAndGonePetsFadeOutThenLeave() {
        var w = world([("a", .idle)])
        XCTAssertEqual(w.pets[0].presence, 0)
        run(&w, seconds: 1)
        XCTAssertEqual(w.pets[0].presence, 1)
        w.sync([DeskPetWorld.Want]())
        XCTAssertTrue(w.pets[0].leaving)
        run(&w, seconds: 1)
        XCTAssertTrue(w.pets.isEmpty)
    }

    func testAPetThatComesBackBeforeItHasFadedStays() {
        var w = world([("a", .idle)])
        run(&w, seconds: 1)
        w.sync([DeskPetWorld.Want]())
        w.step(dt: 0.1)
        w.sync([(id: "a", mood: .idle)])
        run(&w, seconds: 1)
        XCTAssertEqual(w.pets.count, 1)
        XCTAssertFalse(w.pets[0].leaving)
    }

    func testIdlePetsWalkHomeAndSleep() {
        var w = world([("a", .working)])
        run(&w, seconds: 10)
        w.sync([(id: "a", mood: .idle)])
        run(&w, seconds: 5)
        let p = w.pets[0]
        XCTAssertEqual(p.x, DeskPetWorld.bed(p.slot), accuracy: 0.01)
        XCTAssertTrue(p.isAsleep)
        XCTAssertFalse(w.isAnimating())
    }

    func testWorkingPetsStrollNearTheirSpotAndRestInBetween() {
        var w = world([("a", .working)])
        var walkedFrames = 0, frames = 0
        var xs: [Double] = []
        for _ in 0..<(30 * 60) {
            w.step(dt: 1.0 / 30)
            frames += 1
            if w.pets[0].isWalking { walkedFrames += 1 }
            xs.append(w.pets[0].x)
        }
        let p = w.pets[0]
        XCTAssertGreaterThan(Set(xs.map { Int($0) }).count, 3, "it moves")
        XCTAssertTrue(xs.allSatisfy { abs($0 - p.slot) <= w.spacing * 0.35 + 0.01 }, "it stays near its spot")
        XCTAssertLessThan(Double(walkedFrames) / Double(frames), 0.5, "it rests more than it walks")
    }

    func testNeedsYouStopsWalkingAndHopsOnlyNowAndThen() {
        var w = world([("a", .working)])
        run(&w, seconds: 4)
        w.sync([(id: "a", mood: .needsYou)])
        var hopping = 0
        for _ in 0..<(30 * 14) {
            w.step(dt: 1.0 / 30)
            XCTAssertFalse(w.pets[0].isWalking)
            if DeskPetWorld.hop(w.pets[0]) > 0 { hopping += 1 }
        }
        let share = Double(hopping) / Double(30 * 14)
        XCTAssertGreaterThan(share, 0)
        XCTAssertLessThan(share, 0.25)
    }

    func testReduceMotionMeansNoWalkingAndNoHops() {
        var w = world([("a", .working), ("b", .needsYou)])
        run(&w, seconds: 20, reduceMotion: true)
        XCTAssertEqual(w.pets[0].x, w.pets[0].slot)
        XCTAssertEqual(DeskPetWorld.hop(w.pets[1], reduceMotion: true), 0)
        XCTAssertFalse(w.isAnimating(reduceMotion: true))
    }

    func testChangingTheStageMovesSpots() {
        var w = world([("a", .idle)])
        w.stage = 0...500
        XCTAssertEqual(w.pets[0].slot, 440)
    }

    func testPetsSwellSlowlyAsContextFills() {
        var w = DeskPetWorld(stage: 0...1000, seed: 3)
        w.sync([.init(id: "a", mood: .working, fullness: 0.3)])
        XCTAssertEqual(DeskPetWorld.shape(w.pets[0]).width, 1)
        w.sync([.init(id: "a", mood: .working, fullness: 0.95)])
        w.step(dt: 0.5)
        XCTAssertLessThan(w.pets[0].fullness, 0.5, "no sudden jump")
        run(&w, seconds: 5)
        XCTAssertEqual(w.pets[0].fullness, 0.95, accuracy: 0.001)
        XCTAssertGreaterThan(DeskPetWorld.shape(w.pets[0], reduceMotion: true).width, 1.5)
    }

    func testNearlyFullPetsFloatLikeBalloons() {
        var w = DeskPetWorld(stage: 0...1000, seed: 3)
        w.sync([.init(id: "a", mood: .working, fullness: 0.97)])
        run(&w, seconds: 6)
        XCTAssertTrue(w.pets[0].isFloating)
        XCTAssertFalse(w.pets[0].isWalking, "balloons don't stroll")
        XCTAssertGreaterThan(DeskPetWorld.hop(w.pets[0]), 0.5)
        XCTAssertTrue(w.wantsGentleFrames())
        XCTAssertGreaterThan(DeskPetWorld.shape(w.pets[0], reduceMotion: true).width, 1.8)
    }

    func testThePressStompsWhileCompactingAndSqueezesThePetSmaller() {
        var w = DeskPetWorld(stage: 0...1000, seed: 3)
        w.sync([.init(id: "a", mood: .working, fullness: 0.97)])
        run(&w, seconds: 6)
        w.sync([.init(id: "a", mood: .working, fullness: 0.97, compacting: true)])
        XCTAssertTrue(w.pets[0].isPressed)
        XCTAssertFalse(w.pets[0].isFloating, "the press holds it down")
        var flattest = 0.0
        for _ in 0..<(30 * 6) {
            w.step(dt: 1.0 / 30)
            flattest = max(flattest, DeskPetWorld.pressPose(w.pets[0])?.squish ?? 0)
        }
        XCTAssertEqual(flattest, 1, accuracy: 0.05, "it gets squished flat")
        XCTAssertLessThan(w.pets[0].fullness, 0.97)
        XCTAssertGreaterThanOrEqual(w.pets[0].fullness, 0.97 * 0.8 - 0.001, "only partway until it's done")
        XCTAssertTrue(w.pets[0].isPressed, "keeps stomping until the compaction ends")
    }

    func testWhenCompactionEndsThePressFinishesItsStompThenLetsGo() {
        var w = DeskPetWorld(stage: 0...1000, seed: 3)
        w.sync([.init(id: "a", mood: .working, fullness: 0.97, compacting: true)])
        run(&w, seconds: 2)
        w.compacted("a")
        var seconds = 0.0
        while w.pets[0].isPressed && seconds < 5 { w.step(dt: 1.0 / 30); seconds += 1.0 / 30 }
        XCTAssertFalse(w.pets[0].isPressed)
        XCTAssertLessThanOrEqual(seconds, DeskPetWorld.stompLength * 2)
        XCTAssertEqual(w.pets[0].fullness, 0.2, accuracy: 0.001)
        w.step(dt: 0.3)
        XCTAssertGreaterThan(DeskPetWorld.hop(w.pets[0]), 0, "it springs back up")
    }

    func testACompactionSeenOnlyAtTheEndStillGetsAFewStomps() {
        var w = DeskPetWorld(stage: 0...1000, seed: 3)
        w.sync([.init(id: "a", mood: .needsYou, fullness: 0.9)])
        run(&w, seconds: 1)
        w.compacted("a")
        var squishes = 0, wasFlat = false, seconds = 0.0
        while w.pets[0].isPressed && seconds < 10 {
            w.step(dt: 1.0 / 30); seconds += 1.0 / 30
            let flat = (DeskPetWorld.pressPose(w.pets[0])?.squish ?? 0) > 0.9
            if flat && !wasFlat { squishes += 1 }
            wasFlat = flat
        }
        XCTAssertEqual(squishes, DeskPetWorld.quickStomps)
        XCTAssertLessThanOrEqual(w.pets[0].fullness, 0.2)
    }

    func testAStaleHighReadingAfterCompactingDoesNotReinflate() {
        var w = DeskPetWorld(stage: 0...1000, seed: 3)
        w.sync([.init(id: "a", mood: .working, fullness: 0.97)])
        run(&w, seconds: 4)
        w.compacted("a")
        run(&w, seconds: 6)
        XCTAssertLessThanOrEqual(w.pets[0].fullnessGoal, 0.2)
    }
}

final class CompactionTests: XCTestCase {
    func testPreCompactThenCompactedSessionStartTracksCompaction() {
        let store = SessionStore()
        var e = AgentEvent(ts: 100, agent: .claude, event: "UserPromptSubmit", sessionId: "s")
        e.origin = "hook"
        store.apply(e)
        e.ts = 110; e.event = "PreCompact"; e.source = "auto"
        store.apply(e)
        XCTAssertEqual(store.sessions["claude:s"]?.compactingSince, Date(timeIntervalSince1970: 110))
        XCTAssertEqual(store.sessions["claude:s"]?.state, .running, "compacting doesn't change its state")
        e.ts = 140; e.event = "SessionStart"; e.source = "compact"
        store.apply(e)
        XCTAssertNil(store.sessions["claude:s"]?.compactingSince)
        XCTAssertEqual(store.sessions["claude:s"]?.lastCompactedAt, Date(timeIntervalSince1970: 140))
        XCTAssertEqual(store.sessions["claude:s"]?.state, .running)
    }

    func testCompactBoundaryInTheTranscriptMeansContextIsNearlyEmpty() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("compact-\(UUID().uuidString).jsonl")
        let lines = [
            #"{"type":"assistant","message":{"model":"claude-sonnet-4-5","usage":{"input_tokens":190000}}}"#,
            #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"trigger":"auto","preTokens":190000}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(TranscriptProbe.contextUsage(url.path, agent: .claude)?.tokens, 0)
    }
}

final class CompactionContextTests: XCTestCase {
    /// Like a real /compact: the boundary, then a big summary and hundreds of KB of re-attached files, no reply yet.
    func testContextAfterACompactionWithLotsOfAttachmentsUsesPostTokens() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("compact-big-\(UUID().uuidString).jsonl")
        var lines = [
            #"{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":12,"cache_read_input_tokens":958000}}}"#,
            #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"trigger":"manual","preTokens":958000,"postTokens":44387}}"#,
            #"{"type":"user","isCompactSummary":true,"message":{"content":"summary"}}"#,
        ]
        let blob = String(repeating: "x", count: 60_000)
        for _ in 0..<8 { lines.append(#"{"type":"attachment","content":""# + blob + #""}"#) }
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(TranscriptProbe.contextUsage(url.path, agent: .claude)?.tokens, 44387)
    }

    func testAReplyAfterTheCompactionWins() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("compact-reply-\(UUID().uuidString).jsonl")
        let lines = [
            #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"postTokens":44387}}"#,
            #"{"type":"assistant","message":{"usage":{"input_tokens":50000}}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(TranscriptProbe.contextUsage(url.path, agent: .claude)?.tokens, 50000)
    }

    func testHooksMissingANewEventAreReported() {
        let cmd = #"{"type":"command","command":"~/.agenthud/bin/agenthud-report --agent claude","async":true}"#
        let all = HookInstaller.Target.claude.events.filter { $0 != "PreCompact" }
            .map { #""\#($0)":[{"hooks":[\#(cmd)]}]"# }.joined(separator: ",")
        let old = #"{"hooks":{\#(all)}}"#
        XCTAssertEqual(HookInstaller.missingEvents(.claude, in: old), ["PreCompact"])
        let current = #"{"hooks":{\#(all),"PreCompact":[{"hooks":[\#(cmd)]}]}}"#
        XCTAssertEqual(HookInstaller.missingEvents(.claude, in: current), [])
        XCTAssertEqual(HookInstaller.missingEvents(.claude, in: #"{"hooks":{}}"#), [], "not installed at all")
    }
}
