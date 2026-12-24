import simd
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

    func testFacingRelativeForwardAndBackpedal() {
        let forward = RaidMath.facingRelativeMove(padY: 1, facing: 0)
        XCTAssertEqual(forward.dx, 1, accuracy: 1e-9)
        XCTAssertEqual(forward.dz, 0, accuracy: 1e-9)

        let back = RaidMath.facingRelativeMove(padY: -1, facing: 0)
        XCTAssertEqual(back.dx, -1, accuracy: 1e-9)
        XCTAssertEqual(back.dz, 0, accuracy: 1e-9)

        let north = RaidMath.facingRelativeMove(padY: 1, facing: .pi / 2)
        XCTAssertEqual(north.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(north.dz, 1, accuracy: 1e-9)
    }

    func testRightTurnIncreasesFacingTowardPlusZ() {
        // SceneKit +X forward, +Z right: Right increases facing.
        let turned = RaidMath.steerFacing(facing: 0, padX: 1, dt: 0.25)
        XCTAssertEqual(turned, RaidMath.turnRate * 0.25, accuracy: 1e-9)
        XCTAssertGreaterThan(turned, 0)
        XCTAssertGreaterThan(sin(turned), 0, "Right turn from +X must swing toward +Z")
        XCTAssertGreaterThan(cos(turned), 0)

        let left = RaidMath.steerFacing(facing: 0, padX: -1, dt: 0.25)
        XCTAssertEqual(left, -RaidMath.turnRate * 0.25, accuracy: 1e-9)
        XCTAssertLessThan(sin(left), 0)
    }

    func testTankSteerWalksForwardWhileTurningRight() {
        let steered = RaidMath.applyTankSteer(facing: 0, padX: 1, padY: 1, dt: 0.2)
        XCTAssertGreaterThan(steered.facing, 0)
        XCTAssertEqual(steered.dx, cos(steered.facing), accuracy: 1e-9)
        XCTAssertEqual(steered.dz, sin(steered.facing), accuracy: 1e-9)
        XCTAssertGreaterThan(steered.dz, 0)

        let backpedal = RaidMath.applyTankSteer(facing: 0.4, padX: 0, padY: -1, dt: 0.2)
        XCTAssertEqual(backpedal.facing, 0.4, accuracy: 1e-9)
        XCTAssertEqual(backpedal.dx, -cos(0.4), accuracy: 1e-9)
        XCTAssertEqual(backpedal.dz, -sin(0.4), accuracy: 1e-9)
    }

    func testStrafeRightAndLeftKeepFacing() {
        // Looking along +X, Right is +Z and Left is −Z. Facing stays 0.
        let right = RaidMath.facingRelativeStrafe(strafe: 1, facing: 0)
        XCTAssertEqual(right.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(right.dz, 1, accuracy: 1e-9)

        let left = RaidMath.facingRelativeStrafe(strafe: -1, facing: 0)
        XCTAssertEqual(left.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(left.dz, -1, accuracy: 1e-9)

        let heldRight = RaidMath.applyTankSteerAndStrafe(
            facing: 0, padX: 0, padY: 0, strafe: 1, dt: 0.2
        )
        XCTAssertEqual(heldRight.facing, 0, accuracy: 1e-9)
        XCTAssertEqual(heldRight.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(heldRight.dz, 1, accuracy: 1e-9)

        let heldLeft = RaidMath.applyTankSteerAndStrafe(
            facing: 0, padX: 0, padY: 0, strafe: -1, dt: 0.2
        )
        XCTAssertEqual(heldLeft.facing, 0, accuracy: 1e-9)
        XCTAssertEqual(heldLeft.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(heldLeft.dz, -1, accuracy: 1e-9)

        let facing = 0.7
        let northRight = RaidMath.facingRelativeStrafe(strafe: 1, facing: facing)
        XCTAssertEqual(northRight.dx, -sin(facing), accuracy: 1e-9)
        XCTAssertEqual(northRight.dz, cos(facing), accuracy: 1e-9)
        let combined = RaidMath.applyTankSteerAndStrafe(
            facing: facing, padX: 0, padY: 1, strafe: 1, dt: 0.1
        )
        XCTAssertEqual(combined.facing, facing, accuracy: 1e-9)
        let expected = RaidMath.normalizeMove(
            dx: cos(facing) - sin(facing),
            dz: sin(facing) + cos(facing)
        )
        XCTAssertEqual(combined.dx, expected.dx, accuracy: 1e-9)
        XCTAssertEqual(combined.dz, expected.dz, accuracy: 1e-9)
    }

    func testLockedCameraSitsBehindPlayerFacing() {
        XCTAssertEqual(RaidMath.lockedCameraLookYaw(playerFacing: 0, orbitYaw: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(
            RaidMath.lockedCameraPositionYaw(playerFacing: 0, orbitYaw: 0),
            Double.pi,
            accuracy: 1e-9
        )

        let behind = RaidMath.thirdPersonCameraOffset(playerFacing: 0, orbitYaw: 0, distance: 22)
        XCTAssertEqual(behind.x, -22, accuracy: 1e-9)
        XCTAssertEqual(behind.z, 0, accuracy: 1e-9)

        let facing = 0.7
        let orbit = 0.3
        XCTAssertEqual(
            RaidMath.lockedCameraLookYaw(playerFacing: facing, orbitYaw: orbit),
            facing + orbit,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            RaidMath.wrapAngle(RaidMath.lockedCameraPositionYaw(playerFacing: facing, orbitYaw: orbit)),
            RaidMath.wrapAngle(facing + .pi + orbit),
            accuracy: 1e-9
        )
        let offset = RaidMath.thirdPersonCameraOffset(playerFacing: facing, orbitYaw: orbit, distance: 10)
        let look = RaidMath.lockedCameraLookYaw(playerFacing: facing, orbitYaw: orbit)
        XCTAssertEqual(offset.x, -cos(look) * 10, accuracy: 1e-9)
        XCTAssertEqual(offset.z, -sin(look) * 10, accuracy: 1e-9)
    }

    func testCameraOrbitModeMovesRelativeOffsetAndClampsPitch() {
        let orbited = RaidMath.applyCameraOrbit(
            padX: 1,
            padY: 1,
            orbitYaw: 0,
            orbitPitch: RaidMath.defaultOrbitPitch,
            dt: 0.25,
            firstPerson: false
        )
        XCTAssertEqual(orbited.orbitYaw, RaidMath.orbitYawRate * 0.25, accuracy: 1e-9)
        XCTAssertGreaterThan(orbited.orbitPitch, RaidMath.defaultOrbitPitch)

        let lockedYaw = orbited.orbitYaw
        let lockedPitch = orbited.orbitPitch
        // Unhighlighting camera-orbit leaves the relative offset in place; tank
        // steering changes player facing, not the locked orbit.
        let steered = RaidMath.applyTankSteer(facing: 0, padX: -1, padY: 1, dt: 0.25)
        XCTAssertNotEqual(steered.facing, 0)
        XCTAssertEqual(lockedYaw, orbited.orbitYaw, accuracy: 1e-9)
        XCTAssertEqual(lockedPitch, orbited.orbitPitch, accuracy: 1e-9)
        XCTAssertEqual(
            RaidMath.lockedCameraLookYaw(playerFacing: steered.facing, orbitYaw: lockedYaw),
            RaidMath.wrapAngle(steered.facing + lockedYaw),
            accuracy: 1e-9
        )

        let high = RaidMath.applyCameraOrbit(
            padX: 0, padY: 1, orbitYaw: 0, orbitPitch: 1.4, dt: 1, firstPerson: false
        )
        XCTAssertEqual(high.orbitPitch, RaidMath.thirdPersonPitchMax, accuracy: 1e-9)
        let low = RaidMath.applyCameraOrbit(
            padX: 0, padY: -1, orbitYaw: 0, orbitPitch: 0.2, dt: 1, firstPerson: false
        )
        XCTAssertEqual(low.orbitPitch, RaidMath.thirdPersonPitchMin, accuracy: 1e-9)
    }

    func testThirdPersonHemisphereDefaultHeightRadiusAndLevelHorizon() {
        let playerX = 2.0
        let playerZ = 250.0
        let targetY = RaidMath.thirdPersonTargetY
        let radius = RaidMath.thirdPersonRadius(zoom: RaidMath.defaultZoom)
        XCTAssertEqual(radius, 107.8, accuracy: 1e-9)

        let defaultPose = RaidMath.thirdPersonCameraPose(
            playerX: playerX,
            playerZ: playerZ,
            playerFacing: 0,
            orbitYaw: 0,
            elevation: RaidMath.defaultOrbitPitch,
            zoom: RaidMath.defaultZoom
        )
        XCTAssertGreaterThanOrEqual(defaultPose.y, 98)
        XCTAssertLessThanOrEqual(defaultPose.y, 102)

        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.maxCameraZoom), 20, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.minCameraZoom), 450, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.maxCameraZoom, 107.8 / 20, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.clampZoom(20), RaidMath.maxCameraZoom, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.clampZoom(0.1), RaidMath.minCameraZoom, accuracy: 1e-9)

        let closePose = RaidMath.thirdPersonCameraPose(
            playerX: playerX,
            playerZ: playerZ,
            playerFacing: 0,
            orbitYaw: 0,
            elevation: RaidMath.defaultOrbitPitch,
            zoom: RaidMath.maxCameraZoom
        )
        let closeRadius = sqrt(
            pow(closePose.x - playerX, 2)
                + pow(closePose.y - targetY, 2)
                + pow(closePose.z - playerZ, 2)
        )
        XCTAssertEqual(closeRadius, 20, accuracy: 1e-5)

        let widePose = RaidMath.thirdPersonCameraPose(
            playerX: playerX,
            playerZ: playerZ,
            playerFacing: 0,
            orbitYaw: 0,
            elevation: RaidMath.defaultOrbitPitch,
            zoom: RaidMath.minCameraZoom
        )
        let wideRadius = sqrt(
            pow(widePose.x - playerX, 2)
                + pow(widePose.y - targetY, 2)
                + pow(widePose.z - playerZ, 2)
        )
        XCTAssertEqual(wideRadius, 450, accuracy: 1e-5)

        let closeTransform = RaidMath.makeLevelCameraTransform(
            from: SIMD3<Float>(Float(closePose.x), Float(closePose.y), Float(closePose.z)),
            to: SIMD3<Float>(Float(playerX), Float(targetY), Float(playerZ))
        )
        assertLevelCameraTransform(closeTransform, context: "close-up zoom")
        let wideTransform = RaidMath.makeLevelCameraTransform(
            from: SIMD3<Float>(Float(widePose.x), Float(widePose.y), Float(widePose.z)),
            to: SIMD3<Float>(Float(playerX), Float(targetY), Float(playerZ))
        )
        assertLevelCameraTransform(wideTransform, context: "wide tactical zoom")

        let elevations = [RaidMath.thirdPersonPitchMin, 0.6, RaidMath.defaultOrbitPitch, 1.3, RaidMath.thirdPersonPitchMax]
        let yaws = [0.0, 0.7, Double.pi / 2, Double.pi, -1.2, 2.4]
        for elevation in elevations {
            for orbitYaw in yaws {
                let pose = RaidMath.thirdPersonCameraPose(
                    playerX: playerX,
                    playerZ: playerZ,
                    playerFacing: 0.4,
                    orbitYaw: orbitYaw,
                    elevation: elevation,
                    zoom: RaidMath.defaultZoom
                )
                let dx = pose.x - playerX
                let dy = pose.y - targetY
                let dz = pose.z - playerZ
                let distance = sqrt(dx * dx + dy * dy + dz * dz)
                XCTAssertEqual(distance, radius, accuracy: 1e-5, "elevation \(elevation) yaw \(orbitYaw)")

                let transform = RaidMath.makeLevelCameraTransform(
                    from: SIMD3<Float>(Float(pose.x), Float(pose.y), Float(pose.z)),
                    to: SIMD3<Float>(Float(playerX), Float(targetY), Float(playerZ))
                )
                assertLevelCameraTransform(
                    transform,
                    context: "hemisphere elevation=\(elevation) yaw=\(orbitYaw)"
                )
            }
        }
    }

    func testWestWallOcclusionAtStartClearsInsideRoom() {
        let playerX = 0.0
        let playerZ = 250.0
        let behind = RaidMath.thirdPersonCameraPose(
            playerX: 2,
            playerZ: playerZ,
            playerFacing: 0,
            orbitYaw: 0,
            elevation: RaidMath.defaultOrbitPitch,
            zoom: RaidMath.defaultZoom
        )
        XCTAssertLessThan(behind.x, 0)
        XCTAssertTrue(
            RaidMath.perimeterWallOccludesPlayer(
                wall: .west,
                cameraX: behind.x,
                cameraZ: behind.z,
                playerX: playerX,
                playerZ: playerZ
            )
        )
        XCTAssertTrue(
            RaidMath.perimeterWallOccludesPlayer(
                wall: .west,
                cameraX: -4,
                cameraZ: playerZ,
                playerX: 2,
                playerZ: playerZ
            )
        )
        XCTAssertFalse(
            RaidMath.perimeterWallOccludesPlayer(
                wall: .west,
                cameraX: 8,
                cameraZ: playerZ,
                playerX: 2,
                playerZ: playerZ
            )
        )
        XCTAssertFalse(
            RaidMath.perimeterWallOccludesPlayer(
                wall: .east,
                cameraX: behind.x,
                cameraZ: behind.z,
                playerX: playerX,
                playerZ: playerZ
            )
        )
    }

    func testFirstPersonHorizontalFOVClampsAroundDefault() {
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 1), 75, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 0.5), 90, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 3), 45, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 0.1), 90, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(RaidMath.firstPersonHorizontalFOV(zoom: 1.2), 45)
        XCTAssertLessThanOrEqual(RaidMath.firstPersonHorizontalFOV(zoom: 1.2), 90)
        XCTAssertEqual(RaidMath.defaultThirdPersonHorizontalFOV, 75, accuracy: 1e-9)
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

    func testCameraHorizonStaysLevelAcrossPitchedTurns() {
        let dt = 1.0 / RaidMath.defaultTickHz
        let stepsPerTurn = Int(ceil((2 * Double.pi) / (RaidMath.turnRate * dt)))
        let player = SIMD3<Float>(2, 0, 250)

        for firstPerson in [false, true] {
            let pitch = Float(
                RaidMath.clampOrbitPitch(RaidMath.defaultOrbitPitch, firstPerson: firstPerson)
            )
            for padX in [-1.0, 1.0] {
                var yaw = 0.0
                for spin in 0..<10 {
                    for step in 0..<stepsPerTurn {
                        yaw = RaidMath.steerFacing(facing: yaw, padX: padX, dt: dt)
                        let pose = pitchedCameraPose(
                            player: player,
                            yaw: Float(yaw),
                            pitch: pitch,
                            firstPerson: firstPerson
                        )
                        let transform = RaidMath.makeLevelCameraTransform(
                            from: pose.position,
                            to: pose.target
                        )
                        assertLevelCameraTransform(
                            transform,
                            context: "fp=\(firstPerson) padX=\(padX) spin=\(spin) step=\(step) yaw=\(yaw)"
                        )
                    }
                }
            }
        }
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

    func testDefaultThirdPersonCameraHeightIsAbout100Feet() {
        XCTAssertEqual(RaidMath.thirdPersonHemisphereRadius, 107.8, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.defaultThirdPersonElevation, 1.12, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonTargetY, 3.0, accuracy: 1e-9)
        let height = RaidMath.defaultThirdPersonCameraHeight()
        XCTAssertGreaterThanOrEqual(height, 98)
        XCTAssertLessThanOrEqual(height, 102)
        XCTAssertEqual(height, 3.0 + 107.8 * sin(1.12), accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: 1), 107.8, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.maxCameraZoom), 20, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.minCameraZoom), 450, accuracy: 1e-9)
    }

    func testDefaultFirstPersonCameraLooksStraightAhead() {
        XCTAssertEqual(RaidMath.defaultFirstPersonYaw, 0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.defaultFirstPersonPitch, 0, accuracy: 1e-9)
        let look = RaidMath.firstPersonLookTarget(
            playerX: 2,
            playerZ: 250,
            playerFacing: 0,
            orbitYaw: RaidMath.defaultFirstPersonYaw,
            pitch: RaidMath.defaultFirstPersonPitch
        )
        XCTAssertEqual(look.y, RaidMath.firstPersonEyeHeight, accuracy: 1e-9)
        XCTAssertEqual(look.x, 22, accuracy: 1e-9)
        XCTAssertEqual(look.z, 250, accuracy: 1e-9)
    }

    @MainActor
    func testCameraModesKeepIndependentYawPitchAndZoom() {
        let session = RaidSession(playerName: "Nilgirian")
        defer { session.shutdown() }

        XCTAssertEqual(session.cameraMode, .thirdPerson)
        XCTAssertEqual(session.orbitYaw, 0, accuracy: 1e-9)
        XCTAssertEqual(session.orbitPitch, RaidMath.defaultThirdPersonElevation, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 1, accuracy: 1e-9)
        XCTAssertEqual(session.thirdPersonCamera, .thirdPersonDefault)
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)
        XCTAssertEqual(session.firstPersonCamera.pitch, 0, accuracy: 1e-9)

        session.adjustOrbitYaw(by: 0.4)
        session.adjustOrbitPitch(by: 0.1)
        session.setZoom(2)
        let thirdAfterAdjust = session.thirdPersonCamera
        XCTAssertEqual(thirdAfterAdjust.yaw, 0.4, accuracy: 1e-9)
        XCTAssertEqual(thirdAfterAdjust.pitch, RaidMath.defaultThirdPersonElevation + 0.1, accuracy: 1e-9)
        XCTAssertEqual(thirdAfterAdjust.zoom, 2, accuracy: 1e-9)
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)

        session.toggleCamera()
        XCTAssertEqual(session.cameraMode, .firstPerson)
        XCTAssertEqual(session.orbitYaw, 0, accuracy: 1e-9)
        XCTAssertEqual(session.orbitPitch, 0, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 1, accuracy: 1e-9)
        XCTAssertEqual(session.thirdPersonCamera, thirdAfterAdjust)

        session.adjustOrbitYaw(by: -0.25)
        session.adjustOrbitPitch(by: 0.2)
        session.setZoom(1.4)
        let firstAfterAdjust = session.firstPersonCamera
        XCTAssertEqual(firstAfterAdjust.yaw, -0.25, accuracy: 1e-9)
        XCTAssertEqual(firstAfterAdjust.pitch, 0.2, accuracy: 1e-9)
        XCTAssertEqual(firstAfterAdjust.zoom, 1.4, accuracy: 1e-9)
        XCTAssertEqual(session.thirdPersonCamera, thirdAfterAdjust)

        session.resetCamera()
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)
        XCTAssertEqual(session.orbitYaw, 0, accuracy: 1e-9)
        XCTAssertEqual(session.orbitPitch, 0, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 1, accuracy: 1e-9)
        XCTAssertEqual(session.cameraOrbitActive, false)
        XCTAssertEqual(session.thirdPersonCamera, thirdAfterAdjust)

        session.toggleCamera()
        XCTAssertEqual(session.cameraMode, .thirdPerson)
        XCTAssertEqual(session.thirdPersonCamera, thirdAfterAdjust)
        XCTAssertEqual(session.orbitYaw, 0.4, accuracy: 1e-9)
        XCTAssertEqual(session.orbitPitch, RaidMath.defaultThirdPersonElevation + 0.1, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 2, accuracy: 1e-9)
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)

        session.resetCamera()
        XCTAssertEqual(session.thirdPersonCamera, .thirdPersonDefault)
        XCTAssertEqual(session.orbitYaw, 0, accuracy: 1e-9)
        XCTAssertEqual(session.orbitPitch, RaidMath.defaultThirdPersonElevation, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 1, accuracy: 1e-9)
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)
        let resetHeight = RaidMath.thirdPersonCameraPose(
            playerX: 2,
            playerZ: 250,
            playerFacing: 0,
            orbitYaw: session.orbitYaw,
            elevation: session.orbitPitch,
            zoom: session.zoom
        ).y
        XCTAssertGreaterThanOrEqual(resetHeight, 98)
        XCTAssertLessThanOrEqual(resetHeight, 102)
    }

    func testHexFloorAndBrickWallRepeatsKeepWorldTileSizes() {
        XCTAssertEqual(RaidMath.hexFloorWidth, 6.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.hexFloorCircumradius, 6.0 / 3.0.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(RaidMath.hexFloorTileWorldW, 6.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.hexFloorTileWorldH, 3.0.squareRoot() * 6.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.brickWidth, 4.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.brickHeight, 1.5, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.brickTileWorldW, 4.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.brickTileWorldH, 3.0, accuracy: 1e-9)

        assertHexAndBrickSizes(mapLength: 1000, mapWidth: 500, wallHeight: 50)
        assertHexAndBrickSizes(mapLength: 240, mapWidth: 180, wallHeight: 36)
    }

    func testSandboxMobAttackFlashesNameplateForQuarterSecond() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        let mobId = "mob-3062"
        engine.setFacing(0)
        engine.setMove(dx: 1, dz: 0)

        var now: TimeInterval = 1_000
        var flashedAt: TimeInterval?
        for _ in 0..<2_000 {
            engine.tick(dt: 0.05, now: now)
            if engine.world.attackFlashUntil[mobId] != nil {
                flashedAt = now
                break
            }
            now += 0.05
        }

        XCTAssertNotNil(flashedAt, "fido should reach melee and attack the player")
        let attackNow = flashedAt ?? now
        XCTAssertEqual(
            engine.world.attackFlashUntil[mobId] ?? -1,
            attackNow + RaidWorld.attackFlashDuration,
            accuracy: 1e-9
        )
        XCTAssertTrue(engine.world.isAttackFlashing(mobId, now: attackNow))
        XCTAssertEqual(RaidWorld.attackFlashDuration, 0.25, accuracy: 1e-12)

        engine.tick(dt: 0.24, now: attackNow + 0.24)
        XCTAssertEqual(
            engine.world.attackFlashUntil[mobId] ?? -1,
            attackNow + 0.25,
            accuracy: 1e-9
        )
        XCTAssertTrue(engine.world.isAttackFlashing(mobId, now: attackNow + 0.24))

        engine.tick(dt: 0.01, now: attackNow + 0.25)
        XCTAssertNil(engine.world.attackFlashUntil[mobId])
        XCTAssertFalse(engine.world.isAttackFlashing(mobId, now: attackNow + 0.25))
    }

    func testSandboxStrafeMovesWithoutChangingFacing() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        let start = engine.world.selfPlayer
        XCTAssertEqual(start?.facing ?? -1, 0, accuracy: 1e-9)
        let startZ = start?.z ?? 0
        let strafe = RaidMath.facingRelativeStrafe(strafe: 1, facing: start?.facing ?? 0)
        engine.setFacing(start?.facing ?? 0)
        engine.setMove(dx: strafe.dx, dz: strafe.dz)
        engine.tick(dt: 0.25, now: 1)
        let moved = engine.world.selfPlayer
        XCTAssertEqual(moved?.facing ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(moved?.x ?? -1, start?.x ?? 0, accuracy: 1e-6)
        XCTAssertGreaterThan(moved?.z ?? 0, startZ)
    }

    /// Floor `SCNPlane` maps `S` to `mapLength` and `T` to `mapWidth`.
    /// North/South walls are `mapLength` long; East/West walls are `mapWidth` long.
    private func assertHexAndBrickSizes(mapLength: Double, mapWidth: Double, wallHeight: Double) {
        let hex = RaidMath.hexFloorRepeat(mapLength: mapLength, mapWidth: mapWidth)
        XCTAssertEqual(mapLength / hex.s, 6.0, accuracy: 1e-9, "hex width on \(mapLength)×\(mapWidth)")
        XCTAssertEqual(
            mapWidth / hex.t,
            RaidMath.hexFloorTileWorldH,
            accuracy: 1e-9,
            "hex tile height on \(mapLength)×\(mapWidth)"
        )
        XCTAssertEqual(
            (mapWidth / hex.t) / 3.0.squareRoot(),
            6.0,
            accuracy: 1e-9,
            "hex flat-to-flat from tile height on \(mapLength)×\(mapWidth)"
        )

        let northSouth = RaidMath.brickWallRepeat(wallLength: mapLength, wallHeight: wallHeight)
        XCTAssertEqual(mapLength / northSouth.s, 4.0, accuracy: 1e-9, "N/S brick width")
        XCTAssertEqual(wallHeight / northSouth.t, 3.0, accuracy: 1e-9, "N/S brick tile height")
        XCTAssertEqual((wallHeight / northSouth.t) / 2.0, 1.5, accuracy: 1e-9, "N/S brick height")

        let eastWest = RaidMath.brickWallRepeat(wallLength: mapWidth, wallHeight: wallHeight)
        XCTAssertEqual(mapWidth / eastWest.s, 4.0, accuracy: 1e-9, "E/W brick width")
        XCTAssertEqual(wallHeight / eastWest.t, 3.0, accuracy: 1e-9, "E/W brick tile height")
        XCTAssertEqual((wallHeight / eastWest.t) / 2.0, 1.5, accuracy: 1e-9, "E/W brick height")
    }

    private func pitchedCameraPose(
        player: SIMD3<Float>,
        yaw: Float,
        pitch: Float,
        firstPerson: Bool
    ) -> (position: SIMD3<Float>, target: SIMD3<Float>) {
        if firstPerson {
            let eye = Float(RaidMath.firstPersonEyeHeight)
            let look = RaidMath.firstPersonLookTarget(
                playerX: Double(player.x),
                playerZ: Double(player.z),
                playerFacing: Double(yaw),
                orbitYaw: 0,
                pitch: Double(pitch)
            )
            let position = SIMD3<Float>(player.x, eye, player.z)
            let target = SIMD3<Float>(Float(look.x), Float(look.y), Float(look.z))
            return (position, target)
        }

        let pose = RaidMath.thirdPersonCameraPose(
            playerX: Double(player.x),
            playerZ: Double(player.z),
            playerFacing: Double(yaw),
            orbitYaw: 0,
            elevation: Double(pitch),
            zoom: RaidMath.defaultZoom
        )
        return (
            SIMD3<Float>(Float(pose.x), Float(pose.y), Float(pose.z)),
            SIMD3<Float>(player.x, Float(RaidMath.thirdPersonTargetY), player.z)
        )
    }

    /// Horizon is level when roll is zero: world-right stays in the XZ plane,
    /// world-up keeps a positive Y, and the 3×3 basis stays right-handed.
    private func assertLevelCameraTransform(_ transform: simd_float4x4, context: String) {
        let right = SIMD3<Float>(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z)
        let up = SIMD3<Float>(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z)
        let back = SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        XCTAssertLessThan(abs(right.y), 1e-5, "roll leaked into world-right (\(context))")
        XCTAssertGreaterThan(up.y, 0, "camera flipped upside down (\(context))")
        let rotation = simd_float3x3(columns: (right, up, back))
        XCTAssertEqual(simd_determinant(rotation), 1, accuracy: 1e-5, "basis is not right-handed (\(context))")
    }
}
