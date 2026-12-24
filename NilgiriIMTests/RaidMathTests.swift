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

    func testCameraRelativeDPadLookingAlongPlusX() {
        // Spawn camera looks down the room toward +x. Right-handed SceneKit:
        // right = forward × up = (1,0,0) × (0,1,0) = (0,0,1) = +z.
        let up = RaidMath.cameraRelativeMove(padX: 0, padY: 1, cameraYaw: 0)
        XCTAssertEqual(up.dx, 1, accuracy: 1e-9)
        XCTAssertEqual(up.dz, 0, accuracy: 1e-9)

        let down = RaidMath.cameraRelativeMove(padX: 0, padY: -1, cameraYaw: 0)
        XCTAssertEqual(down.dx, -1, accuracy: 1e-9)
        XCTAssertEqual(down.dz, 0, accuracy: 1e-9)

        let right = RaidMath.cameraRelativeMove(padX: 1, padY: 0, cameraYaw: 0)
        XCTAssertEqual(right.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(right.dz, 1, accuracy: 1e-9)

        let left = RaidMath.cameraRelativeMove(padX: -1, padY: 0, cameraYaw: 0)
        XCTAssertEqual(left.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(left.dz, -1, accuracy: 1e-9)

        let cameraRight = RaidMath.cameraRight(yaw: 0)
        XCTAssertEqual(cameraRight.x, 0, accuracy: 1e-9)
        XCTAssertEqual(cameraRight.z, 1, accuracy: 1e-9)
    }

    func testCameraRelativeDPadFollowsYaw() {
        let yaw = Double.pi / 2
        let up = RaidMath.cameraRelativeMove(padX: 0, padY: 1, cameraYaw: yaw)
        XCTAssertEqual(up.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(up.dz, 1, accuracy: 1e-9)

        // Looking along +z, right = (0,0,1) × (0,1,0) = (−1, 0, 0).
        let right = RaidMath.cameraRelativeMove(padX: 1, padY: 0, cameraYaw: yaw)
        XCTAssertEqual(right.dx, -1, accuracy: 1e-9)
        XCTAssertEqual(right.dz, 0, accuracy: 1e-9)
    }

    func testSceneKitYawMapsLocalPlusXToFacing() {
        let samples = [0.0, 0.7, Double.pi / 2, Double.pi, -1.2, 2.4]
        for facing in samples {
            let yaw = RaidMath.sceneKitYaw(facing: facing)
            let world = RaidMath.worldDirection(sceneKitYaw: yaw)
            XCTAssertEqual(world.x, cos(facing), accuracy: 1e-9, "facing \(facing)")
            XCTAssertEqual(world.z, sin(facing), accuracy: 1e-9, "facing \(facing)")
        }

        // Uncorrected SceneKit yaw would send +X to (cos θ, −sin θ).
        let wrong = RaidMath.worldDirection(sceneKitYaw: 0.7)
        XCTAssertEqual(wrong.z, -sin(0.7), accuracy: 1e-9)
        XCTAssertNotEqual(wrong.z, sin(0.7), accuracy: 1e-9)
    }

    func testFacingArcAllowsFrontAndRejectsBehind() {
        XCTAssertTrue(
            RaidMath.isFacing(fromX: 0, fromZ: 0, facing: 0, targetX: 10, targetZ: 0)
        )
        XCTAssertTrue(
            RaidMath.isFacing(
                fromX: 0, fromZ: 0, facing: 0,
                targetX: 10, targetZ: 10 * tan(RaidMath.facingHalfAngle - 0.01)
            )
        )
        XCTAssertFalse(
            RaidMath.isFacing(fromX: 0, fromZ: 0, facing: 0, targetX: -10, targetZ: 0)
        )
        XCTAssertFalse(
            RaidMath.isFacing(fromX: 0, fromZ: 0, facing: 0, targetX: 0, targetZ: 10)
        )
    }

    func testSelfCastFacingAlwaysSucceeds() {
        XCTAssertTrue(
            RaidMath.isFacing(fromX: 4, fromZ: 9, facing: 1.3, targetX: 4, targetZ: 9)
        )
        XCTAssertTrue(
            RaidMath.isFacing(
                fromX: 4, fromZ: 9, facing: .pi,
                targetX: 4, targetZ: 9,
                halfAngleRadians: 0
            )
        )
    }

    func testHotButtonCommandAppendsTarget() {
        XCTAssertEqual(ActionShortcut.command(text: "hit", target: nil), "hit")
        XCTAssertEqual(ActionShortcut.command(text: "hit", target: "fido"), "hit fido")
        XCTAssertEqual(ActionShortcut.command(text: "  look  ", target: " spider "), "look spider")
        XCTAssertNil(ActionShortcut.command(text: "   ", target: "fido"))
    }

    func testSandboxHealUpdatesManaAndArbitraryCommandsEnterTheRaid() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        XCTAssertEqual(engine.world.selfPlayer?.mana, 50)
        engine.command("heal")
        XCTAssertEqual(engine.world.selfPlayer?.mana, 40)
        XCTAssertEqual(engine.world.selfPlayer?.hp, 100)
        engine.command("quaff blue")
        XCTAssertEqual(engine.log.last, "quaff blue")
        engine.command("recite recall")
        XCTAssertEqual(engine.log.last, "recite recall")
    }
}
