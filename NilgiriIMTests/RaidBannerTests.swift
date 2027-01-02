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
        stack.add("+10 XP!")
        stack.add("LEVEL!")
        XCTAssertEqual(stack.entries.map(\.message), ["+10 XP!", "LEVEL!"])
        XCTAssertEqual(stack.entries.map(\.lift), [1, 0])
        XCTAssertEqual(stack.entries.map(\.fading), [true, false])
    }

    func testRapidChainKeepsOnlyThreeNewest() {
        var stack = AwardStack()
        for n in 1...5 { stack.add("+\(n) XP!") }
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
        stack.add("+10 XP!")
        stack.beginDeath()
        XCTAssertTrue(stack.entries.isEmpty)
        XCTAssertNil(stack.add("+20 XP!"))
        XCTAssertTrue(stack.deathActive)
        XCTAssertEqual(stack.waiting, ["+10 XP!", "+20 XP!"])
        stack.endDeath()
        XCTAssertFalse(stack.deathActive)
        XCTAssertTrue(stack.waiting.isEmpty)
        XCTAssertEqual(stack.entries.map(\.message), ["+10 XP!", "+20 XP!"])
        XCTAssertEqual(stack.entries.map(\.lift), [1, 0])
    }
}
