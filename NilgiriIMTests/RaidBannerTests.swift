import XCTest
@testable import NilgiriIM

@MainActor
final class RaidBannerTests: XCTestCase {
    func testRaidLineProducesBanners() {
        let ledger = RaidBannerLedger()
        XCTAssertEqual(ledger.raidShows("You gain 87 experience points!"), ["+87 XP!"])
        XCTAssertEqual(ledger.raidShows("\u{001B}[1;33mYou raise a level!\u{001B}[0m"), ["LEVEL!"])
        XCTAssertEqual(ledger.raidShows("Sorry, you are dead."), ["YOU ARE DEAD!"])
        XCTAssertEqual(ledger.raidShows("The beastly fido misses you."), [])
        XCTAssertEqual(ledger.raidShows("You gain 11 hit points."), [])
    }

    func testRaidFirstThenIMCopyIsSuppressedOnce() {
        let ledger = RaidBannerLedger()
        ledger.setRaidPresented(true)
        _ = ledger.raidShows("You gain 87 experience points!")
        _ = ledger.raidShows("Sorry, you are dead.")
        ledger.setRaidPresented(false)
        // Back in chat, the mirrored lines arrive (or are replayed).
        XCTAssertEqual(ledger.filterIMProgress("You gain 87 experience points! <3h 100m 90v>"), [])
        XCTAssertTrue(ledger.suppressIMDeath("Sorry, you are dead."))
        // A later identical award in normal play still flashes.
        XCTAssertEqual(ledger.filterIMProgress("You gain 87 experience points!"), ["+87 XP!"])
        XCTAssertFalse(ledger.suppressIMDeath("Sorry, you are dead."))
    }

    func testIMFirstWhileRaidOpenIsHeldBack() {
        let ledger = RaidBannerLedger()
        ledger.setRaidPresented(true)
        XCTAssertEqual(ledger.filterIMProgress("You gain 12 experience points!"), [])
        XCTAssertTrue(ledger.suppressIMDeath("You are DEAD!!"))
        XCTAssertTrue(ledger.suppressIMPromptDeath())
        // The raid still shows its own copy.
        XCTAssertEqual(ledger.raidShows("You gain 12 experience points!"), ["+12 XP!"])
        ledger.setRaidPresented(false)
        // Nothing is owed, so normal play afterwards is unchanged.
        XCTAssertEqual(ledger.filterIMProgress("You gain 12 experience points!"), ["+12 XP!"])
        XCTAssertFalse(ledger.suppressIMPromptDeath())
    }

    @MainActor
    private func makeAwardSession() -> RaidSession {
        let handoff = RaidHandoffPayload(
            raidId: "raid-awards", roomId: 1202, wsURL: "ws://127.0.0.1:1/raid",
            joinToken: UUID().uuidString, playerId: nil
        )
        let session = RaidSession(playerName: "Nilgirian", handoff: handoff, logStore: RaidLogStore())
        session.stopLive()
        return session
    }

    @MainActor
    private func sendText(_ session: RaidSession, _ lines: String...) {
        session.receiveInboundForTesting(.text(RaidTextMessage(type: "text", lines: lines)))
    }

    func testBackToBackXPLinesRetainBothAwardsInOrder() throws {
        let ledger = RaidBannerLedger.shared
        ledger.setRaidPresented(false)
        let session = makeAwardSession()
        defer { ledger.setRaidPresented(false) }

        // Two separate log lines before the view renders, as in the reported raid.
        sendText(session, "You gain 83 experience points!")
        let first = try XCTUnwrap(session.progressPulse)
        sendText(session, "The beastly fido is dead.")
        sendText(session, "You gain 3 experience points!")
        let latest = try XCTUnwrap(session.progressPulse)

        XCTAssertEqual(first.messages, ["+83 XP!"])
        XCTAssertGreaterThan(latest.id, first.id)
        let delivered = latest.messagesToShow(after: 0)
        XCTAssertEqual(delivered, ["+83 XP!", "+3 XP!"])

        var stack = AwardStack()
        for message in delivered { stack.add(message, at: 0) }
        XCTAssertEqual(stack.entries.map(\.message), ["+83 XP!"])
        XCTAssertEqual(stack.queued, ["+3 XP!"])

        // An overlay that already showed the first award gets only the second.
        XCTAssertEqual(latest.messagesToShow(after: first.id), ["+3 XP!"])
        // A recreated overlay starts at the latest id and replays nothing.
        XCTAssertEqual(latest.messagesToShow(after: latest.id), [])
    }

    func testAwardHistoryIsBoundedAndSurvivesOnlyInCurrentPulse() throws {
        RaidBannerLedger.shared.setRaidPresented(false)
        let session = makeAwardSession()
        for n in 1...40 {
            sendText(session, "You gain \(n) experience points!")
        }
        let latest = try XCTUnwrap(session.progressPulse)
        XCTAssertEqual(latest.history.count, 32)
        XCTAssertEqual(latest.messagesToShow(after: 0), (9...40).map { "+\($0) XP!" })

        // Clearing the IM pulse on a character switch drops its earlier awards.
        let next = ProgressPulse.appending(id: 50, messages: ["+5 XP!"], to: nil)
        XCTAssertEqual(next.messagesToShow(after: 0), ["+5 XP!"])
    }

    func testNormalTextPlayUnaffected() {
        let ledger = RaidBannerLedger()
        XCTAssertEqual(ledger.filterIMProgress("You gain 5 experience points!"), ["+5 XP!"])
        XCTAssertFalse(ledger.suppressIMDeath("Sorry, you are dead."))
        XCTAssertFalse(ledger.suppressIMPromptDeath())
    }
}

final class AwardStackTests: XCTestCase {
    func testNewAwardPushesPreviousUpAndFadesIt() {
        var stack = AwardStack()
        stack.add("+10 XP!", at: 0)
        stack.add("LEVEL!", at: 1)
        XCTAssertEqual(stack.entries.map(\.message), ["+10 XP!", "LEVEL!"])
        XCTAssertEqual(stack.entries.map(\.lift), [1, 0])
        XCTAssertEqual(stack.entries.map(\.fading), [true, false])
    }

    func testRapidChainKeepsOnlyThreeNewest() {
        var stack = AwardStack()
        for n in 1...5 { stack.add("+\(n) XP!", at: Double(n)) }
        XCTAssertEqual(stack.entries.map(\.message), ["+3 XP!", "+4 XP!", "+5 XP!"])
        XCTAssertEqual(stack.entries.map(\.lift), [2, 1, 0])
        stack.remove(stack.entries[0].id)
        XCTAssertEqual(stack.entries.count, 2)
        let current = stack.entries.last!.id
        stack.beginFade(current)
        XCTAssertTrue(stack.entries.last!.fading)
        XCTAssertEqual(stack.entries.last!.lift, 0)
    }

    func testAwardsWaitWhileDeathIsShowing() {
        var stack = AwardStack()
        stack.add("+10 XP!", at: 0)
        stack.beginDeath()
        XCTAssertTrue(stack.entries.isEmpty)
        XCTAssertNil(stack.add("+20 XP!", at: 0.1))
        XCTAssertTrue(stack.deathActive)
        XCTAssertEqual(stack.waiting, ["+10 XP!", "+20 XP!"])
        stack.endDeath(at: 5)
        XCTAssertFalse(stack.deathActive)
        XCTAssertTrue(stack.waiting.isEmpty)
        // Released together: the first takes the center, the second waits its turn.
        XCTAssertEqual(stack.entries.map(\.message), ["+10 XP!"])
        XCTAssertEqual(stack.queued, ["+20 XP!"])
        stack.promoteQueued(at: 5.8)
        XCTAssertEqual(stack.entries.map(\.message), ["+10 XP!", "+20 XP!"])
        XCTAssertEqual(stack.entries.map(\.lift), [1, 0])
    }
/// Two awards in the same instant (one pulse): the first stays centered
    /// for at least 0.8 s before the second pushes it, and both are shown.
    func testSameInstantAwardsKeepFirstPrimaryForMinimumTime() {
        var stack = AwardStack()
        let t = 100.0
        stack.add("+83 XP!", at: t)
        stack.add("+3 XP!", at: t)
        XCTAssertEqual(stack.entries.map(\.message), ["+83 XP!"])
        XCTAssertEqual(stack.primary?.message, "+83 XP!")
        XCTAssertEqual(stack.entries.first?.fading, false)
        XCTAssertEqual(stack.queued, ["+3 XP!"])

        XCTAssertNil(stack.promoteQueued(at: t + 0.79))
        XCTAssertEqual(stack.primary?.message, "+83 XP!")
        XCTAssertEqual(stack.timeUntilPromotion(at: t + 0.4) ?? -1, 0.4, accuracy: 0.0001)

        XCTAssertNotNil(stack.promoteQueued(at: t + 0.8))
        XCTAssertEqual(stack.entries.map(\.message), ["+83 XP!", "+3 XP!"])
        XCTAssertEqual(stack.entries.map(\.lift), [1, 0])
        XCTAssertEqual(stack.entries.map(\.fading), [true, false])
        XCTAssertNotEqual(stack.entries[0].id, stack.entries[1].id)
        XCTAssertTrue(stack.queued.isEmpty)
        XCTAssertNil(stack.timeUntilPromotion(at: t + 0.8))
    }

    func testQueuedAwardsPromoteInOrderEachWithMinimumTime() {
        var stack = AwardStack()
        for m in ["+1 XP!", "+2 XP!", "+3 XP!"] { stack.add(m, at: 0) }
        XCTAssertEqual(stack.primary?.message, "+1 XP!")
        XCTAssertEqual(stack.queued, ["+2 XP!", "+3 XP!"])
        stack.promoteQueued(at: 0.8)
        XCTAssertEqual(stack.entries.map(\.message), ["+1 XP!", "+2 XP!"])
        XCTAssertNil(stack.promoteQueued(at: 1.0))
        stack.promoteQueued(at: 1.6)
        XCTAssertEqual(stack.entries.map(\.message), ["+1 XP!", "+2 XP!", "+3 XP!"])
        XCTAssertEqual(stack.entries.map(\.lift), [2, 1, 0])
    }

    func testDeathKeepsQueuedAwardsAndReleasesThemInOrder() {
        var stack = AwardStack()
        stack.add("+83 XP!", at: 0)
        stack.add("+3 XP!", at: 0)
        stack.beginDeath()
        XCTAssertTrue(stack.entries.isEmpty)
        XCTAssertTrue(stack.queued.isEmpty)
        XCTAssertEqual(stack.waiting, ["+83 XP!", "+3 XP!"])
        stack.add("LEVEL!", at: 0.2)
        XCTAssertEqual(stack.waiting, ["+83 XP!", "+3 XP!", "LEVEL!"])
        stack.endDeath(at: 3)
        XCTAssertEqual(stack.primary?.message, "+83 XP!")
        XCTAssertEqual(stack.queued, ["+3 XP!", "LEVEL!"])
        XCTAssertNil(stack.promoteQueued(at: 3.5))
        stack.promoteQueued(at: 3.8)
        XCTAssertEqual(stack.primary?.message, "+3 XP!")
    }
}
