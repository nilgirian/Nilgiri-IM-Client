import XCTest
@testable import NilgiriIM

@MainActor
final class RaidDeathExitTests: XCTestCase {
    private let initJson = """
    {"type":"raid_init","raid_id":"raid-death-1","room_id":1202,"self_id":"player-1","initiator_id":"player-1",
     "map":{"length":1000,"width":500,"height_cap":50},"start":{"x":0,"z":250},"tick_hz":25,
     "entities":[
       {"id":"player-1","kind":"player","label":"Nilgirian","x":10,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":["initiator"],"hp":100,"max_hp":100},
       {"id":"player-2","kind":"player","label":"Friend","x":12,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":[],"hp":100,"max_hp":100}
     ]}
    """

    private func makeSession() throws -> RaidSession {
        let session = RaidSession(playerName: "Nilgirian", logStore: RaidLogStore())
        session.useLiveModeForTesting()
        session.receiveInboundForTesting(try RaidWire.decodeInbound(initJson))
        return session
    }

    private func send(_ session: RaidSession, _ json: String) throws {
        session.receiveInboundForTesting(try RaidWire.decodeInbound(json))
    }

    private func tick(_ entities: String) -> String {
        "{\"type\":\"state_tick\",\"raid_id\":\"raid-death-1\",\"tick\":5,\"t\":1000,\"entities\":[\(entities)]}"
    }

    func testDelayIsClipDurationPlusOneSecond() {
        XCTAssertEqual(RaidDeathExit.delay(clipDuration: 3.167), 4.167, accuracy: 1e-9)
        XCTAssertEqual(RaidDeathExit.delay(clipDuration: 2.567), 3.567, accuracy: 1e-9)
        // Part of the clip already played: only the rest counts.
        XCTAssertEqual(RaidDeathExit.delay(clipDuration: 3.0, elapsed: 1.0), 3.0, accuracy: 1e-9)
    }

    func testDelayFallsBackWhenClipUnknownAndIsCapped() {
        XCTAssertEqual(RaidDeathExit.delay(clipDuration: nil), 3.5, accuracy: 1e-9)
        XCTAssertEqual(RaidDeathExit.delay(clipDuration: 0), 3.5, accuracy: 1e-9)
        XCTAssertEqual(RaidDeathExit.delay(clipDuration: .nan), 3.5, accuracy: 1e-9)
        XCTAssertEqual(RaidDeathExit.delay(clipDuration: 20), 6.0, accuracy: 1e-9)
        XCTAssertEqual(RaidDeathExit.maximumDelay, 6.0)
    }

    func testWipeDeathHoldsRaidThenDismissesAfterClipPlusOneSecond() async throws {
        let session = try makeSession()
        defer { session.shutdown() }
        var dismissed = 0
        session.onDismiss = { dismissed += 1 }
        session.deathClipProgressProvider = { RaidDeathClipProgress(duration: 0.3, elapsed: 0) }

        try send(session, #"{"type":"event","kind":"death","entity_id":"player-1"}"#)
        try send(session, #"{"type":"raid_end","reason":"wipe","raid_id":"raid-death-1"}"#)
        XCTAssertTrue(session.deathExitPending)
        XCTAssertEqual(dismissed, 0)
        XCTAssertEqual(session.deathBannerID, 1, "red death banner shows during the delay")
        XCTAssertTrue(session.world.selfPlayer?.isDead ?? false)

        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(dismissed, 0, "still holding before 0.3 + 1.0 s")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(dismissed, 1)
        XCTAssertFalse(session.deathExitPending)
    }

    func testDeathWhileOthersLiveKeepsLocalBodyAndDismissesAfterFallback() async throws {
        let session = try makeSession()
        defer { session.shutdown() }
        var dismissed = 0
        session.onDismiss = { dismissed += 1 }
        // Server removes the dead player and leaves their corpse; no clip info available.
        try send(session, tick("""
        {"id":"player-2","kind":"player","label":"Friend","x":12,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":[],"hp":100,"max_hp":100},
        {"id":"corpse-player-1","kind":"corpse","label":"a corpse of Nilgirian","x":10,"y":0,"z":250,"facing":0,"radius":1,"height":1,"model_id":"corpse","anim_state":"death","flags":["dead"],"sex":"male"}
        """))
        try send(session, #"{"type":"raid_ended","reason":"left","raid_id":"raid-death-1"}"#)
        XCTAssertTrue(session.deathExitPending)
        let body = session.world.selfPlayer
        XCTAssertNotNil(body, "local model stays in the scene")
        XCTAssertEqual(body?.animState, .death)
        XCTAssertNil(session.world.entity(id: "corpse-player-1"), "no duplicate body")
        XCTAssertEqual(session.deathBannerID, 1)

        try await Task.sleep(for: .milliseconds(3000))
        XCTAssertEqual(dismissed, 0, "fallback 2.5 + 1.0 s has not passed")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(dismissed, 1)
    }

    func testDeathExitIsCappedAtSixSeconds() async throws {
        let session = try makeSession()
        defer { session.shutdown() }
        var dismissed = 0
        session.onDismiss = { dismissed += 1 }
        session.deathClipProgressProvider = { RaidDeathClipProgress(duration: 60, elapsed: 0) }
        try send(session, #"{"type":"event","kind":"death","entity_id":"player-1"}"#)
        try send(session, #"{"type":"raid_end","reason":"wipe"}"#)
        XCTAssertTrue(session.deathExitPending)
        try await Task.sleep(for: .milliseconds(5300))
        XCTAssertEqual(dismissed, 0)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(dismissed, 1)
    }

    func testCloseDuringDeathDelayDismissesImmediately() async throws {
        let session = try makeSession()
        defer { session.shutdown() }
        var dismissed = 0
        session.onDismiss = { dismissed += 1 }
        try send(session, #"{"type":"event","kind":"death","entity_id":"player-1"}"#)
        try send(session, #"{"type":"raid_end","reason":"wipe"}"#)
        XCTAssertTrue(session.deathExitPending)
        session.dismiss()
        XCTAssertEqual(dismissed, 1)
        XCTAssertFalse(session.deathExitPending)
        try await Task.sleep(for: .milliseconds(3800))
        XCTAssertEqual(dismissed, 1, "the delayed dismissal does not fire again")
    }

    func testLeavingAliveIsNotDelayed() throws {
        let session = try makeSession()
        defer { session.shutdown() }
        var dismissed = 0
        session.onDismiss = { dismissed += 1 }
        try send(session, #"{"type":"event","kind":"death","entity_id":"player-2"}"#)
        try send(session, #"{"type":"raid_end","reason":"left"}"#)
        XCTAssertFalse(session.localPlayerDied)
        XCTAssertFalse(session.deathExitPending)
    }

    func testDownedStunDoesNotCountAsDeath() throws {
        let session = try makeSession()
        defer { session.shutdown() }
        try send(session, tick("""
        {"id":"player-1","kind":"player","label":"Nilgirian","x":10,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"stun","flags":["stunned"],"hp":-5,"max_hp":100},
        {"id":"player-2","kind":"player","label":"Friend","x":12,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":[],"hp":100,"max_hp":100}
        """))
        XCTAssertFalse(session.localPlayerDied)
        try send(session, #"{"type":"raid_end","reason":"terminated"}"#)
        XCTAssertFalse(session.deathExitPending)
    }

    func testDeathLineShowsBannerOnlyOnce() throws {
        let session = try makeSession()
        defer { session.shutdown() }
        try send(session, #"{"type":"event","kind":"death","entity_id":"player-1"}"#)
        try send(session, #"{"type":"raid_end","reason":"wipe"}"#)
        XCTAssertEqual(session.deathBannerID, 1)
        try send(session, #"{"type":"text","lines":["Sorry, you are dead."]}"#)
        XCTAssertEqual(session.deathBannerID, 1)
    }

    func testDeathBannerStaysFullyVisibleUntilDismissal() async throws {
        let session = try makeSession()
        defer { session.shutdown() }
        let awards = AwardStackController()
        let banner = RaidDeathBannerController()
        defer { banner.cancel() }
        var dismissed = false
        var visibleAtDismissal = false
        session.onDismiss = {
            dismissed = true
            visibleAtDismissal = session.holdsDeathBanner && banner.shown && banner.opacity == 1
        }
        session.deathClipProgressProvider = { RaidDeathClipProgress(duration: 3.0, elapsed: 0) }

        // The banner starts with normal timing before the raid ends.
        try send(session, #"{"type":"text","lines":["Sorry, you are dead."]}"#)
        banner.play(awards: awards, hold: session.holdsDeathBanner)
        XCTAssertFalse(banner.held)
        try send(session, #"{"type":"raid_end","reason":"wipe"}"#)
        XCTAssertTrue(session.holdsDeathBanner)
        banner.hold(awards: awards)
        awards.add(["+10 XP!"])

        // Past the normal 2 s hold and 0.8 s fade, still before dismissal at 4 s.
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(550))
            XCTAssertFalse(dismissed)
            XCTAssertTrue(session.holdsDeathBanner)
            XCTAssertTrue(banner.shown)
            XCTAssertEqual(banner.opacity, 1)
            XCTAssertTrue(awards.stack.deathActive)
            XCTAssertTrue(awards.stack.entries.isEmpty)
            XCTAssertEqual(awards.stack.waiting, ["+10 XP!"])
        }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(dismissed)
        XCTAssertTrue(visibleAtDismissal, "banner is still fully visible when the raid closes")
    }

    func testClosingRaidKeepsDeathBannerUntilDismissal() throws {
        let session = try makeSession()
        let awards = AwardStackController()
        let banner = RaidDeathBannerController()
        defer { banner.cancel() }
        var dismissed = 0
        session.onDismiss = {
            dismissed += 1
            XCTAssertTrue(session.holdsDeathBanner)
            XCTAssertTrue(banner.shown)
            XCTAssertEqual(banner.opacity, 1)
        }
        try send(session, #"{"type":"event","kind":"death","entity_id":"player-1"}"#)
        try send(session, #"{"type":"raid_end","reason":"wipe"}"#)
        banner.play(awards: awards, hold: session.holdsDeathBanner)
        XCTAssertTrue(banner.held)
        session.dismiss()
        XCTAssertEqual(dismissed, 1)
    }

    func testOtherExitsDoNotHoldDeathBanner() throws {
        let session = try makeSession()
        defer { session.shutdown() }
        try send(session, #"{"type":"raid_end","reason":"left"}"#)
        XCTAssertFalse(session.holdsDeathBanner)
        let awards = AwardStackController()
        let banner = RaidDeathBannerController()
        banner.play(awards: awards, hold: false)
        XCTAssertTrue(banner.shown)
        XCTAssertFalse(banner.held)
        banner.cancel()
    }
}
