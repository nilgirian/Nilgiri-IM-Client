import XCTest
@testable import NilgiriIM

final class RaidMathTests: XCTestCase {
    func testPlayerStartClampsInward() {
        let spawn = RaidMath.clampSpawn(x: 0, z: 250, radius: 2, length: 1000, width: 500)
        XCTAssertEqual(spawn.x, 2, accuracy: 0.0001)
        XCTAssertEqual(spawn.z, 250, accuracy: 0.0001)
    }

    func testBossEdgeSpawnClampsToRadius() {
        let spawn = RaidMath.clampSpawn(x: 1000, z: 250, radius: 6, length: 1000, width: 500)
        XCTAssertEqual(spawn.x, 994, accuracy: 0.0001)
        XCTAssertEqual(spawn.z, 250, accuracy: 0.0001)
    }

    func testItemHalfExtentClamp() {
        let spawn = RaidMath.clampSpawn(x: 0, z: 0, radius: 1, length: 1000, width: 500)
        XCTAssertEqual(spawn.x, 1, accuracy: 0.0001)
        XCTAssertEqual(spawn.z, 1, accuracy: 0.0001)
    }

    func testCircleMeleeReachUsesSurfaceDistance() {
        // Centres 7 ft apart, radii 2 and 3 → surface gap 2 ft, inside 3 ft reach.
        XCTAssertTrue(
            RaidMath.circlesInMeleeReach(x1: 0, z1: 0, r1: 2, x2: 7, z2: 0, r2: 3)
        )
        // Centres 9 ft apart → surface gap 4 ft, outside 3 ft reach.
        XCTAssertFalse(
            RaidMath.circlesInMeleeReach(x1: 0, z1: 0, r1: 2, x2: 9, z2: 0, r2: 3)
        )
    }

    func testPlayerBoxReach() {
        // Player radius 2, box half-extent 1 at 6 ft: closest point is 5 ft, surface 3 ft.
        XCTAssertTrue(
            RaidMath.circleInMeleeReachOfBox(
                px: 0, pz: 0, playerRadius: 2,
                boxX: 6, boxZ: 0, halfExtent: 1
            )
        )
        XCTAssertFalse(
            RaidMath.circleInMeleeReachOfBox(
                px: 0, pz: 0, playerRadius: 2,
                boxX: 6.2, boxZ: 0, halfExtent: 1
            )
        )
    }

    func testAoERadius() {
        XCTAssertTrue(RaidMath.inAoERange(x1: 0, z1: 0, x2: 25, z2: 0))
        XCTAssertFalse(RaidMath.inAoERange(x1: 0, z1: 0, x2: 25.1, z2: 0))
    }

    func testLineOfSightBlockedByBox() {
        let blockers = [(x: 5.0, z: 0.0, halfExtent: 1.0)]
        XCTAssertFalse(
            RaidMath.hasLineOfSight(fromX: 0, fromZ: 0, toX: 10, toZ: 0, blockers: blockers)
        )
        XCTAssertTrue(
            RaidMath.hasLineOfSight(fromX: 0, fromZ: 0, toX: 10, toZ: 8, blockers: blockers)
        )
    }

    func testCirclePushedOutOfBox() {
        let resolved = RaidMath.resolveCircleBox(
            px: 0, pz: 0, radius: 2,
            boxX: 0, boxZ: 0, halfExtent: 1,
            length: 1000, width: 500
        )
        XCTAssertFalse(
            RaidMath.circleOverlapsBox(
                px: resolved.x, pz: resolved.z, radius: 2,
                boxX: 0, boxZ: 0, halfExtent: 1
            )
        )
    }

    func testStartTouchUsesPlayerRadius() {
        XCTAssertTrue(
            RaidMath.radiusTouchesStart(px: 2, pz: 250, radius: 2, startX: 0, startZ: 250)
        )
        XCTAssertFalse(
            RaidMath.radiusTouchesStart(px: 5, pz: 250, radius: 2, startX: 0, startZ: 250)
        )
    }
}
