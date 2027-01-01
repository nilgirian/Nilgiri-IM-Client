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
