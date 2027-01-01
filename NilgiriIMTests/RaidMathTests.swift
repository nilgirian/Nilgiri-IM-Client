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

    func testCirclePushedOutOfCircle() {
        let resolved = RaidMath.resolveCircleCircle(
            px: 21, pz: 20, radius: 2,
            otherX: 20, otherZ: 20, otherRadius: 3,
            length: 1000, width: 500
        )
        let dist = RaidMath.distance(x1: resolved.x, z1: resolved.z, x2: 20, z2: 20)
        XCTAssertGreaterThanOrEqual(dist, 5 - 1e-9)
    }

    func testResolveMovementStopsAtSolidCircleAndBox() {
        let intoMob = RaidMath.resolveMovement(
            x: 10, z: 20, dx: 4, dz: 0, radius: 2,
            boxes: [],
            circles: [(x: 16, z: 20, radius: 3)],
            length: 1000, width: 500
        )
        XCTAssertGreaterThanOrEqual(
            RaidMath.distance(x1: intoMob.x, z1: intoMob.z, x2: 16, z2: 20),
            5 - 1e-9
        )
        XCTAssertTrue(
            RaidMath.circlesInMeleeReach(
                x1: intoMob.x, z1: intoMob.z, r1: 2,
                x2: 16, z2: 20, r2: 3
            )
        )

        let intoItem = RaidMath.resolveMovement(
            x: 10, z: 20, dx: 4, dz: 0, radius: 2,
            boxes: [(x: 14, z: 20, halfExtent: 1)],
            circles: [],
            length: 1000, width: 500
        )
        XCTAssertFalse(
            RaidMath.circleOverlapsBox(
                px: intoItem.x, pz: intoItem.z, radius: 2,
                boxX: 14, boxZ: 20, halfExtent: 1
            )
        )
        XCTAssertTrue(
            RaidMath.circleInMeleeReachOfBox(
                px: intoItem.x, pz: intoItem.z, playerRadius: 2,
                boxX: 14, boxZ: 20, halfExtent: 1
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

    func testEntranceSemicircleArchesInwardFromEachWall() {
        XCTAssertEqual(RaidMath.entranceInnerRadius, 5.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceOuterRadius, 20.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceMarkerY, 0.04, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceInnerOpacity, 0.50, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceOuterOpacity, 0.10, accuracy: 1e-9)

        assertEntranceSemicircle(
            startX: 0, startZ: 250, mapLength: 1000, mapWidth: 500,
            wall: .west, inwardX: 1, inwardZ: 0,
            arcStart: -.pi / 2, arcEnd: .pi / 2,
            apexX: 20, apexZ: 250
        )
        assertEntranceSemicircle(
            startX: 1000, startZ: 250, mapLength: 1000, mapWidth: 500,
            wall: .east, inwardX: -1, inwardZ: 0,
            arcStart: .pi / 2, arcEnd: 3 * .pi / 2,
            apexX: 980, apexZ: 250
        )
        assertEntranceSemicircle(
            startX: 500, startZ: 0, mapLength: 1000, mapWidth: 500,
            wall: .south, inwardX: 0, inwardZ: 1,
            arcStart: 0, arcEnd: .pi,
            apexX: 500, apexZ: 20
        )
        assertEntranceSemicircle(
            startX: 500, startZ: 500, mapLength: 1000, mapWidth: 500,
            wall: .north, inwardX: 0, inwardZ: -1,
            arcStart: .pi, arcEnd: 2 * .pi,
            apexX: 500, apexZ: 480
        )
        // Custom Room 1203-style START still picks the matching wall.
        XCTAssertEqual(
            RaidMath.entranceMarkerWall(startX: 0, startZ: 90, mapLength: 240, mapWidth: 180),
            .west
        )
        XCTAssertEqual(
            RaidMath.entranceMarkerWall(startX: 240, startZ: 40, mapLength: 240, mapWidth: 180),
            .east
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
        XCTAssertEqual(RaidMath.defaultOrbitPitch, Double.pi / 4, accuracy: 1e-9)
        XCTAssertEqual(radius, RaidMath.defaultThirdPersonRadius, accuracy: 1e-9)
        XCTAssertEqual(radius, 22.0 / sin(Double.pi / 4), accuracy: 1e-9)

        let defaultPose = RaidMath.thirdPersonCameraPose(
            playerX: playerX,
            playerZ: playerZ,
            playerFacing: 0,
            orbitYaw: 0,
            elevation: RaidMath.defaultOrbitPitch,
            zoom: RaidMath.defaultZoom
        )
        XCTAssertGreaterThanOrEqual(defaultPose.y, 24)
        XCTAssertLessThanOrEqual(defaultPose.y, 26)
        let defaultHorizontal = hypot(defaultPose.x - playerX, defaultPose.z - playerZ)
        XCTAssertEqual(defaultHorizontal, 22, accuracy: 0.01)

        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.maxCameraZoom), 20.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.minCameraZoom), RaidMath.defaultThirdPersonRadius, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.maxCameraZoom, RaidMath.defaultThirdPersonRadius / (20.0 / 3.0), accuracy: 1e-9)
        XCTAssertEqual(RaidMath.minCameraZoom, 1.0, accuracy: 1e-9)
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
        XCTAssertEqual(closeRadius, 20.0 / 3.0, accuracy: 1e-5)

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
        XCTAssertEqual(wideRadius, RaidMath.defaultThirdPersonRadius, accuracy: 1e-5)
        let highestPose = RaidMath.thirdPersonCameraPose(
            playerX: playerX,
            playerZ: playerZ,
            playerFacing: 0,
            orbitYaw: 0,
            elevation: RaidMath.thirdPersonPitchMax,
            zoom: RaidMath.minCameraZoom
        )
        XCTAssertLessThanOrEqual(highestPose.y, 250.0)
        XCTAssertEqual(
            highestPose.y,
            RaidMath.thirdPersonTargetY + RaidMath.defaultThirdPersonRadius * sin(RaidMath.thirdPersonPitchMax),
            accuracy: 1e-9
        )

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
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 1), RaidMath.defaultFirstPersonHorizontalFOV, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.defaultFirstPersonHorizontalFOV, 113.82244830326627, accuracy: 1e-6)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 0.5), RaidMath.firstPersonHorizontalFOVMax, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOVMax, 126.86989764584402, accuracy: 1e-6)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 3), 45, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: 0.1), RaidMath.firstPersonHorizontalFOVMax, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(RaidMath.firstPersonHorizontalFOV(zoom: 1.2), 45)
        XCTAssertLessThanOrEqual(RaidMath.firstPersonHorizontalFOV(zoom: 1.2), RaidMath.firstPersonHorizontalFOVMax)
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

    func testWrapNameplateBreaksShortDescriptionsAtWordBoundaries() {
        XCTAssertEqual(RaidMath.wrapNameplate("the beastly fido"), ["the beastly fido"])
        XCTAssertEqual(RaidMath.wrapNameplate("  the queen spider  "), ["the queen spider"])
        XCTAssertEqual(RaidMath.wrapNameplate("fido"), ["fido"])
        XCTAssertEqual(RaidMath.wrapNameplate("Nilgirian"), ["Nilgirian"])
        XCTAssertEqual(RaidMath.wrapNameplate("abcdefghijkl"), ["abcdefghijkl"])
        XCTAssertEqual(RaidMath.wrapNameplate("the beastly fido", maxLineLength: 12), ["the beastly", "fido"])
        XCTAssertEqual(RaidMath.wrapNameplate("a marble fountain", maxLineLength: 12), ["a marble", "fountain"])
    }

    func testWrapNameplateHardBreaksOnlyTokensLongerThanTheLine() {
        let long = "abcdefghijklmnopqrstuvwxy"
        XCTAssertEqual(long.count, 25)
        let lines = RaidMath.wrapNameplate(long)
        XCTAssertEqual(lines.map(\.count), [22, 3])
        XCTAssertEqual(lines.joined(), long)
        let narrow = RaidMath.wrapNameplate(long, maxLineLength: 12)
        XCTAssertEqual(narrow, ["abcdefghijkl", "mnopqrstuvwx", "y"])
    }

    func testWrapNameplateReflowsServerFixedWidthCoinLabel() {
        // The MUD sends the coin's room description pre-wrapped every 12 characters.
        let serverLabel = "One miserabl\ne gold coin \nis lying her\ne."
        let lines = RaidMath.wrapNameplate(serverLabel)
        XCTAssertEqual(lines, ["One miserable gold", "coin is lying here."])
        XCTAssertEqual(lines.joined(separator: " "), "One miserable gold coin is lying here.")
        for line in lines {
            XCTAssertLessThanOrEqual(line.count, RaidMath.nameplateMaxLineLength)
        }
        // A server newline placed before a space must not double the space.
        XCTAssertEqual(RaidMath.wrapNameplate("the beastly\n fido"), ["the beastly fido"])
        XCTAssertEqual(RaidMath.undoFixedWidthWrap("the dungeon \nboss"), "the dungeon boss")
    }

    func testWrapNameplateKeepsExactLengthWordsAndTrailingPunctuation() {
        let exact = String(repeating: "a", count: 22)
        XCTAssertEqual(RaidMath.wrapNameplate(exact), [exact])
        XCTAssertEqual(RaidMath.wrapNameplate(exact + " b"), [exact, "b"])
        XCTAssertEqual(RaidMath.wrapNameplate("b " + exact), ["b", exact])
        // "Stop, thief!" is 12 characters and fits exactly on a 12-character line.
        XCTAssertEqual(RaidMath.wrapNameplate("Stop, thief! Run.", maxLineLength: 12), ["Stop, thief!", "Run."])
        XCTAssertEqual(RaidMath.wrapNameplate("\"Hello,\" she said.", maxLineLength: 12), ["\"Hello,\" she", "said."])
        XCTAssertEqual(RaidMath.wrapNameplate("a rusty sword lies here.", maxLineLength: 12), ["a rusty", "sword lies", "here."])
    }

    func testSandboxNameplatesUseShortDescriptionsAndKeywords() {
        let world = RaidWorld.room1202Sandbox(playerName: "Nilgirian")
        let fido = world.entity(id: "mob-3062")
        let spider = world.entity(id: "mob-16004")
        XCTAssertEqual(fido?.label, "the beastly fido")
        XCTAssertEqual(fido?.keyword, "fido")
        XCTAssertEqual(fido?.targetKeyword, "fido")
        XCTAssertEqual(spider?.label, "the queen spider")
        XCTAssertEqual(spider?.keyword, "spider")
        XCTAssertEqual(spider?.targetKeyword, "spider")
        XCTAssertEqual(world.entity(id: "player-1")?.label, "Nilgirian")
        XCTAssertEqual(RaidMath.wrapNameplate(fido?.label ?? ""), ["the beastly fido"])
        XCTAssertEqual(ActionShortcut.command(text: "hit", target: fido?.targetKeyword), "hit fido")
        XCTAssertEqual(ActionShortcut.command(text: "kick", target: spider?.targetKeyword), "kick spider")

        let coin = world.entity(id: "item-21")
        let fountain = world.entity(id: "item-3033")
        XCTAssertEqual(coin?.label, "a gold coin")
        XCTAssertEqual(coin?.keyword, "coin")
        XCTAssertEqual(coin?.targetKeyword, "coin")
        XCTAssertEqual(fountain?.label, "a marble fountain")
        XCTAssertEqual(fountain?.keyword, "fountain")
        XCTAssertEqual(fountain?.targetKeyword, "fountain")
        XCTAssertEqual(RaidMath.wrapNameplate(coin?.label ?? ""), ["a gold coin"])
        XCTAssertEqual(RaidMath.wrapNameplate(fountain?.label ?? ""), ["a marble fountain"])
        XCTAssertEqual(ActionShortcut.command(text: "get", target: coin?.targetKeyword), "get coin")
        XCTAssertEqual(ActionShortcut.command(text: "drink", target: fountain?.targetKeyword), "drink fountain")
    }

    func testSandboxHealUpdatesManaAndArbitraryCommandsEnterTheRaid() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        XCTAssertEqual(engine.world.selfPlayer?.mana, 50)
        engine.command("heal", now: 10)
        XCTAssertEqual(engine.world.selfPlayer?.mana, 40)
        XCTAssertEqual(engine.world.selfPlayer?.hp, 100)
        engine.command("quaff blue", now: 10 + RaidMath.actionCadenceInterval)
        XCTAssertEqual(engine.log.last, "quaff blue")
        engine.command("recite recall", now: 10 + RaidMath.actionCadenceInterval * 2)
        XCTAssertEqual(engine.log.last, "recite recall")
    }

    func testDefaultThirdPersonCameraHeightIsAbout100Feet() {
        XCTAssertEqual(RaidMath.defaultOrbitPitch, Double.pi / 4, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.defaultThirdPersonElevation, Double.pi / 4, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.defaultThirdPersonRadius, 22.0 / sin(Double.pi / 4), accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonHemisphereRadius, RaidMath.defaultThirdPersonRadius, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonTargetY, 3.0, accuracy: 1e-9)
        let pose = RaidMath.thirdPersonCameraPose(
            playerX: 0,
            playerZ: 0,
            playerFacing: 0,
            orbitYaw: 0,
            elevation: RaidMath.defaultOrbitPitch,
            zoom: RaidMath.defaultZoom
        )
        let height = RaidMath.defaultThirdPersonCameraHeight()
        XCTAssertEqual(height, pose.y, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(height, 24)
        XCTAssertLessThanOrEqual(height, 26)
        XCTAssertEqual(height, 25.0, accuracy: 1e-9)
        let horizontal = hypot(pose.x, pose.z)
        XCTAssertEqual(horizontal, 22.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: 1), RaidMath.defaultThirdPersonRadius, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.maxCameraZoom), 20.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.minCameraZoom), RaidMath.defaultThirdPersonRadius, accuracy: 1e-9)
    }

    func testCompassNeedleAngleCardinalHeadings() {
        let north = RaidMath.roomNorthHeading(startX: 0, startZ: 250, bossX: 1000, bossZ: 250)
        XCTAssertEqual(north, 0, accuracy: 1e-9)
        XCTAssertEqual(
            RaidMath.roomNorthHeading(startX: 0, startZ: 250, bossX: nil, bossZ: nil),
            0,
            accuracy: 1e-9
        )

        let facingBoss = RaidMath.compassNeedleAngle(northHeading: north, cameraLookYaw: north)
        XCTAssertEqual(facingBoss, 0, accuracy: 1e-9)

        let turnedRight = RaidMath.compassNeedleAngle(
            northHeading: north,
            cameraLookYaw: north + Double.pi / 2
        )
        XCTAssertEqual(turnedRight, -Double.pi / 2, accuracy: 1e-9)

        let turnedLeft = RaidMath.compassNeedleAngle(
            northHeading: north,
            cameraLookYaw: north - Double.pi / 2
        )
        XCTAssertEqual(turnedLeft, Double.pi / 2, accuracy: 1e-9)

        let facingAway = RaidMath.compassNeedleAngle(
            northHeading: north,
            cameraLookYaw: north + Double.pi
        )
        XCTAssertEqual(abs(facingAway), Double.pi, accuracy: 1e-9)

        var world = RaidWorld.room1202Sandbox(playerName: "Nilgirian")
        XCTAssertEqual(world.roomNorthHeading, 0, accuracy: 1e-9)
        if var boss = world.boss {
            boss.x = 400
            boss.z = 80
            world.replace(boss)
        }
        XCTAssertEqual(world.roomNorthHeading, 0, accuracy: 1e-9)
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
        XCTAssertEqual(session.orbitPitch, Double.pi / 4, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 1, accuracy: 1e-9)
        XCTAssertEqual(session.thirdPersonCamera, .thirdPersonDefault)
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)
        XCTAssertEqual(session.firstPersonCamera.pitch, 0, accuracy: 1e-9)

        session.adjustOrbitYaw(by: 0.4)
        session.adjustOrbitPitch(by: 0.1)
        session.setZoom(1.4)
        let thirdAfterAdjust = session.thirdPersonCamera
        XCTAssertEqual(thirdAfterAdjust.yaw, 0.4, accuracy: 1e-9)
        XCTAssertEqual(thirdAfterAdjust.pitch, Double.pi / 4 + 0.1, accuracy: 1e-9)
        XCTAssertEqual(thirdAfterAdjust.zoom, 1.4, accuracy: 1e-9)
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
        XCTAssertEqual(session.orbitPitch, Double.pi / 4 + 0.1, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 1.4, accuracy: 1e-9)
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)

        session.resetCamera()
        XCTAssertEqual(session.thirdPersonCamera, .thirdPersonDefault)
        XCTAssertEqual(session.orbitYaw, 0, accuracy: 1e-9)
        XCTAssertEqual(session.orbitPitch, Double.pi / 4, accuracy: 1e-9)
        XCTAssertEqual(session.zoom, 1, accuracy: 1e-9)
        XCTAssertEqual(session.firstPersonCamera, .firstPersonDefault)
        let resetPose = RaidMath.thirdPersonCameraPose(
            playerX: 2,
            playerZ: 250,
            playerFacing: 0,
            orbitYaw: session.orbitYaw,
            elevation: session.orbitPitch,
            zoom: session.zoom
        )
        XCTAssertGreaterThanOrEqual(resetPose.y, 24)
        XCTAssertLessThanOrEqual(resetPose.y, 26)
        XCTAssertEqual(hypot(resetPose.x - 2, resetPose.z - 250), 22, accuracy: 0.01)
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

        assertHexAndBrickSizes(mapLength: 1000, mapWidth: 500, wallHeight: RaidMath.perimeterWallHeight)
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

    func testSandboxPlayerCannotWalkThroughFidoOrBoss() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        engine.setFacing(0)
        engine.setMove(dx: 1, dz: 0)

        var now: TimeInterval = 1
        var closestFido = Double.infinity
        for _ in 0..<800 {
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            guard let player = engine.world.selfPlayer, player.isDead == false else {
                break
            }
            if let fido = engine.world.entity(id: "mob-3062") {
                let dist = RaidMath.distance(x1: player.x, z1: player.z, x2: fido.x, z2: fido.z)
                closestFido = min(closestFido, dist)
                XCTAssertGreaterThanOrEqual(
                    dist,
                    player.radius + fido.radius - 1e-6,
                    "player clipped through fido"
                )
                XCTAssertLessThanOrEqual(player.x, fido.x + 1e-6, "player walked through fido")
            }
        }

        let player = engine.world.selfPlayer
        let fido = engine.world.entity(id: "mob-3062")
        XCTAssertNotNil(player)
        XCTAssertNotNil(fido)
        XCTAssertGreaterThanOrEqual(closestFido, (player?.radius ?? 0) + (fido?.radius ?? 0) - 1e-6)
        XCTAssertLessThanOrEqual(
            closestFido - (player?.radius ?? 0) - (fido?.radius ?? 0),
            RaidMath.meleeReach + 0.05,
            "player should be able to stand against fido"
        )
        XCTAssertTrue(
            RaidMath.circlesInMeleeReach(
                x1: player?.x ?? 0, z1: player?.z ?? 0, r1: player?.radius ?? 0,
                x2: fido?.x ?? 0, z2: fido?.z ?? 0, r2: fido?.radius ?? 0
            )
        )

        engine.setTarget("mob-3062")
        engine.setFacing(RaidMath.facing(dx: (fido?.x ?? 0) - (player?.x ?? 0), dz: (fido?.z ?? 0) - (player?.z ?? 0)))
        engine.tick(dt: 0, now: now)
        engine.hotButton("attack", now: now)
        XCTAssertTrue(engine.log.contains { $0.contains("You hit the beastly fido") }, "melee should work while standing against fido")
    }

    func testSandboxPlayerCannotWalkThroughCoin() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        guard let coin = engine.world.entity(id: "item-21") else {
            return XCTFail("missing coin")
        }

        var now: TimeInterval = 1
        var closestSurface = Double.infinity
        for _ in 0..<1_200 {
            guard let player = engine.world.selfPlayer else {
                return XCTFail("missing player")
            }
            walk(engine, towardX: coin.x, towardZ: coin.z, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            guard let moved = engine.world.selfPlayer else {
                return XCTFail("missing player")
            }
            XCTAssertFalse(
                RaidMath.circleOverlapsBox(
                    px: moved.x, pz: moved.z, radius: moved.radius,
                    boxX: coin.x, boxZ: coin.z, halfExtent: coin.radius
                ),
                "player walked through the coin"
            )
            closestSurface = min(
                closestSurface,
                RaidMath.circleToBoxSurfaceDistance(
                    px: moved.x, pz: moved.z, playerRadius: moved.radius,
                    boxX: coin.x, boxZ: coin.z, halfExtent: coin.radius
                )
            )
        }

        XCTAssertGreaterThanOrEqual(closestSurface, -1e-6)
        XCTAssertLessThanOrEqual(closestSurface, 0.35, "player should stop against the coin")
        let player = engine.world.selfPlayer
        XCTAssertTrue(
            RaidMath.circleInMeleeReachOfBox(
                px: player?.x ?? 0, pz: player?.z ?? 0, playerRadius: player?.radius ?? 0,
                boxX: coin.x, boxZ: coin.z, halfExtent: coin.radius
            )
        )
        engine.setFacing(
            RaidMath.facing(dx: coin.x - (player?.x ?? 0), dz: coin.z - (player?.z ?? 0))
        )
        engine.hotButton("loot", now: now)
        XCTAssertTrue(engine.log.contains { $0.contains("You pick up a gold coin") }, "loot reach should work against the coin")
    }

    func testSandboxMobsChasingPlayerDoNotOverlap() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        var now: TimeInterval = 1

        // Skirt south of fido so both fido and the spider can chase.
        for _ in 0..<500 {
            walk(engine, towardX: 500, towardZ: 180, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            assertLiveCharactersSeparated(engine)
        }
        for _ in 0..<500 {
            walk(engine, towardX: 930, towardZ: 250, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            assertLiveCharactersSeparated(engine)
        }
        engine.setMove(dx: 0, dz: 0)
        for _ in 0..<400 {
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            assertLiveCharactersSeparated(engine)
        }

        let fido = engine.world.entity(id: "mob-3062")
        let boss = engine.world.entity(id: "mob-16004")
        XCTAssertEqual(fido?.animState == .idle || fido?.animState == .walk || fido?.animState == .attack, true)
        XCTAssertNotNil(boss)
    }

    func testSandboxWalkOverDeadMobCorpseIsNotBlocked() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        var now: TimeInterval = 1
        engine.setFacing(0)
        engine.setMove(dx: 1, dz: 0)
        for _ in 0..<2_000 {
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            guard let player = engine.world.selfPlayer, let fido = engine.world.entity(id: "mob-3062") else {
                break
            }
            if RaidMath.circlesInMeleeReach(
                x1: player.x, z1: player.z, r1: player.radius,
                x2: fido.x, z2: fido.z, r2: fido.radius
            ) {
                break
            }
        }

        engine.setTarget("mob-3062")
        for _ in 0..<8 {
            guard let player = engine.world.selfPlayer, let fido = engine.world.entity(id: "mob-3062") else { break }
            engine.setFacing(RaidMath.facing(dx: fido.x - player.x, dz: fido.z - player.z))
            engine.setMove(dx: 0, dz: 0)
            engine.tick(dt: 0, now: now)
            engine.hotButton("attack", now: now)
            engine.tick(dt: RaidMath.fightRoundInterval, now: now)
            now += RaidMath.fightRoundInterval
        }

        XCTAssertNil(engine.world.entity(id: "mob-3062"), "fido should be dead")
        guard let corpse = engine.world.entities.first(where: { $0.kind == .corpse }) else {
            return XCTFail("missing fido corpse")
        }
        XCTAssertEqual(corpse.radius, 3, accuracy: 1e-9)
        XCTAssertEqual(corpse.height, 5, accuracy: 1e-9)

        let startX = engine.world.selfPlayer?.x ?? 0
        for _ in 0..<80 {
            walk(engine, towardX: corpse.x + 12, towardZ: corpse.z, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
        }
        let player = engine.world.selfPlayer
        XCTAssertGreaterThan(player?.x ?? 0, startX + 4, "player should keep walking after the kill")
        XCTAssertGreaterThan(
            player?.x ?? 0,
            corpse.x,
            "player should be able to walk over the corpse"
        )
    }

    func testSandboxPlayerCanStandAgainstFountainAndDrink() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        guard let fountain = engine.world.entity(id: "item-3033") else {
            return XCTFail("missing fountain")
        }
        var now: TimeInterval = 1
        // Stay north of fido so the walk to the fountain is not blocked by a chase.
        for _ in 0..<400 {
            walk(engine, towardX: 2, towardZ: 420, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
        }
        for _ in 0..<1600 {
            walk(engine, towardX: fountain.x, towardZ: 420, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            assertLiveCharactersSeparated(engine)
        }
        for _ in 0..<400 {
            walk(engine, towardX: fountain.x, towardZ: fountain.z, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            assertLiveCharactersSeparated(engine)
            guard let player = engine.world.selfPlayer else { break }
            XCTAssertFalse(
                RaidMath.circleOverlapsBox(
                    px: player.x, pz: player.z, radius: player.radius,
                    boxX: fountain.x, boxZ: fountain.z, halfExtent: fountain.radius
                )
            )
        }
        let player = engine.world.selfPlayer
        XCTAssertTrue(
            RaidMath.circleInMeleeReachOfBox(
                px: player?.x ?? 0, pz: player?.z ?? 0, playerRadius: player?.radius ?? 0,
                boxX: fountain.x, boxZ: fountain.z, halfExtent: fountain.radius
            )
        )
        engine.setFacing(
            RaidMath.facing(
                dx: fountain.x - (player?.x ?? 0),
                dz: fountain.z - (player?.z ?? 0)
            )
        )
        engine.command("drink", now: now)
        XCTAssertTrue(engine.log.contains { $0.contains("You drink a marble fountain") })
    }

    func testFightRoundCadenceConstantsMatchNeoNilgiriPulse() {
        XCTAssertEqual(RaidMath.fightRoundInterval, 1.753, accuracy: 1e-12)
        XCTAssertEqual(RaidMath.actionCadenceInterval, 1.753, accuracy: 1e-12)
        XCTAssertEqual(RaidMath.kickStunDuration, 5.259, accuracy: 1e-12)
        XCTAssertEqual(RaidMath.meleeRoundSeconds, RaidMath.fightRoundInterval, accuracy: 1e-12)
    }

    func testSandboxMeleeHonorsFightRoundCadence() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        var now = standAgainstFido(engine)
        engine.setTarget("mob-3062")
        faceFido(engine, now: now)

        let hpBefore = engine.world.entity(id: "mob-3062")?.hp ?? 0
        engine.hotButton("attack", now: now)
        XCTAssertEqual(engine.world.entity(id: "mob-3062")?.hp ?? -1, hpBefore - 12, accuracy: 1e-9)
        XCTAssertEqual(engine.log.filter { $0.contains("You hit the beastly fido") }.count, 1)

        engine.command("hit", now: now + RaidMath.fightRoundInterval - 0.001)
        XCTAssertEqual(engine.world.entity(id: "mob-3062")?.hp ?? -1, hpBefore - 12, accuracy: 1e-9)
        XCTAssertEqual(engine.log.filter { $0.contains("You hit the beastly fido") }.count, 1)
        XCTAssertEqual(engine.log.filter { $0 == "Wait a moment." }.count, 1)

        engine.hotButton("attack", now: now + 0.2)
        engine.command("hit fido", now: now + 0.4)
        XCTAssertEqual(engine.log.filter { $0.contains("You hit the beastly fido") }.count, 1)
        XCTAssertEqual(engine.log.filter { $0 == "Wait a moment." }.count, 1)

        now += RaidMath.fightRoundInterval
        engine.hotButton("attack", now: now)
        XCTAssertEqual(engine.world.entity(id: "mob-3062")?.hp ?? -1, hpBefore - 24, accuracy: 1e-9)
        XCTAssertEqual(engine.log.filter { $0.contains("You hit the beastly fido") }.count, 2)
    }

    func testSandboxFountainDrinkHonorsActionCadence() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        var now = standAgainstFountain(engine)
        faceFountain(engine, now: now)

        engine.command("drink", now: now)
        XCTAssertEqual(engine.log.filter { $0.contains("You drink a marble fountain") }.count, 1)

        engine.command("drink", now: now + RaidMath.actionCadenceInterval - 0.001)
        engine.tap(entityId: "item-3033", now: now + 0.3)
        engine.hotButton("use", now: now + 0.5)
        XCTAssertEqual(engine.log.filter { $0.contains("You drink a marble fountain") }.count, 1)
        XCTAssertEqual(engine.log.filter { $0 == "Wait a moment." }.count, 1)

        now += RaidMath.actionCadenceInterval
        engine.command("drink", now: now)
        XCTAssertEqual(engine.log.filter { $0.contains("You drink a marble fountain") }.count, 2)
    }

    func testSandboxKickAppliesThreeRoundActionLag() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        var now = standAgainstFido(engine)
        engine.setTarget("mob-3062")
        faceFido(engine, now: now)

        engine.hotButton("kick", now: now)
        XCTAssertTrue(engine.log.contains { $0.contains("You kick the beastly fido") })
        XCTAssertEqual(engine.world.entity(id: "mob-3062")?.isStunned, true)

        engine.hotButton("attack", now: now + RaidMath.kickStunDuration - 0.001)
        engine.command("hit", now: now + RaidMath.fightRoundInterval)
        XCTAssertEqual(engine.log.filter { $0.contains("You hit the beastly fido") }.count, 0)
        XCTAssertEqual(engine.log.filter { $0 == "Wait a moment." }.count, 1)

        now += RaidMath.kickStunDuration
        engine.tick(dt: 0, now: now)
        XCTAssertEqual(engine.world.entity(id: "mob-3062")?.isStunned, false)
        faceFido(engine, now: now)
        engine.hotButton("attack", now: now)
        XCTAssertEqual(engine.log.filter { $0.contains("You hit the beastly fido") }.count, 1)
    }

    func testSandboxLeaveTargetAndLookIgnoreActionCadence() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        engine.command("heal", now: 5)
        engine.tap(entityId: "mob-3062", now: 5.05)
        XCTAssertEqual(engine.world.targetedId, "mob-3062")
        engine.command("look", now: 5.1)
        XCTAssertTrue(engine.log.contains { $0.contains("You look at") || $0.contains("You see") })
        let start = engine.world.selfPlayer
        engine.setMove(dx: 0, dz: 1)
        engine.tick(dt: 0.25, now: 5.15)
        XCTAssertGreaterThan(engine.world.selfPlayer?.z ?? 0, start?.z ?? 0)
        engine.hotButton("leave", now: 5.2)
        XCTAssertFalse(engine.log.contains { $0 == "Wait a moment." })
        XCTAssertTrue(
            engine.log.contains { $0.contains("You leave the raid.") }
                || engine.log.contains { $0.contains("Move to the raid entrance to leave.") }
        )
    }

    func testEntranceMarkerAlphaFadesFromInnerToOuterRadius() {
        XCTAssertEqual(RaidMath.entranceMarkerAlpha(distance: 0), 0.50, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceMarkerAlpha(distance: 2.5), 0.50, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceMarkerAlpha(distance: 5), 0.50, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceMarkerAlpha(distance: 12.5), 0.30, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceMarkerAlpha(distance: 20), 0.10, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceMarkerAlpha(distance: 20.01), 0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.entranceMarkerAlpha(distance: 40), 0, accuracy: 1e-9)

        let mid = RaidMath.entranceMarkerAlpha(distance: 8.75)
        XCTAssertEqual(mid, 0.40, accuracy: 1e-9)
    }

    func testIsTouchingEntranceUsesInnerRadiusPlusPlayerRadius() {
        let playerRadius = RaidMath.playerRadius
        XCTAssertEqual(playerRadius, 2.0, accuracy: 1e-9)
        XCTAssertTrue(
            RaidMath.isTouchingEntrance(
                playerX: 2, playerZ: 250, playerRadius: playerRadius,
                startX: 0, startZ: 250
            )
        )
        XCTAssertTrue(
            RaidMath.isTouchingEntrance(
                playerX: 7, playerZ: 250, playerRadius: playerRadius,
                startX: 0, startZ: 250
            )
        )
        XCTAssertFalse(
            RaidMath.isTouchingEntrance(
                playerX: 7.01, playerZ: 250, playerRadius: playerRadius,
                startX: 0, startZ: 250
            )
        )
        XCTAssertTrue(
            RaidMath.isTouchingEntrance(
                playerX: 0, playerZ: 257, playerRadius: playerRadius,
                startX: 0, startZ: 250
            )
        )
        XCTAssertFalse(
            RaidMath.isTouchingEntrance(
                playerX: 0, playerZ: 257.1, playerRadius: playerRadius,
                startX: 0, startZ: 250
            )
        )
    }

    func testSandboxLeaveSucceedsWhenTouchingEntranceAndRejectsWhenOutside() {
        let touching = RaidSandboxEngine(playerName: "Nilgirian")
        let spawn = touching.world.selfPlayer
        XCTAssertEqual(spawn?.x ?? -1, 2, accuracy: 1e-9)
        XCTAssertEqual(spawn?.z ?? -1, 250, accuracy: 1e-9)
        XCTAssertTrue(
            RaidMath.isTouchingEntrance(
                playerX: spawn?.x ?? 0, playerZ: spawn?.z ?? 0, playerRadius: spawn?.radius ?? 0,
                startX: touching.world.startX, startZ: touching.world.startZ
            )
        )
        touching.command("leave", now: 1)
        XCTAssertTrue(touching.isEnded)
        XCTAssertTrue(touching.log.contains { $0.contains("You leave the raid.") })

        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        var now: TimeInterval = 1
        engine.setFacing(0)
        engine.setMove(dx: 1, dz: 0)
        for _ in 0..<40 {
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            guard let player = engine.world.selfPlayer else {
                return XCTFail("missing player")
            }
            let dist = RaidMath.distance(
                x1: player.x, z1: player.z,
                x2: engine.world.startX, z2: engine.world.startZ
            )
            if dist > RaidMath.entranceInnerRadius + player.radius + 0.2 {
                break
            }
        }
        engine.setMove(dx: 0, dz: 0)
        engine.tick(dt: 0, now: now)
        guard let outside = engine.world.selfPlayer else {
            return XCTFail("missing player")
        }
        XCTAssertFalse(
            RaidMath.isTouchingEntrance(
                playerX: outside.x, playerZ: outside.z, playerRadius: outside.radius,
                startX: engine.world.startX, startZ: engine.world.startZ
            )
        )
        engine.command("leave", now: now)
        XCTAssertFalse(engine.isEnded)
        XCTAssertTrue(engine.log.contains { $0 == "Move to the raid entrance to leave." })
        XCTAssertFalse(engine.log.contains { $0.contains("You leave the raid.") })

        engine.setFacing(.pi)
        engine.setMove(dx: -1, dz: 0)
        for _ in 0..<80 {
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            guard let player = engine.world.selfPlayer else {
                return XCTFail("missing player")
            }
            if RaidMath.isTouchingEntrance(
                playerX: player.x, playerZ: player.z, playerRadius: player.radius,
                startX: engine.world.startX, startZ: engine.world.startZ
            ) {
                break
            }
        }
        engine.setMove(dx: 0, dz: 0)
        engine.tick(dt: 0, now: now)
        guard let back = engine.world.selfPlayer else {
            return XCTFail("missing player")
        }
        XCTAssertTrue(
            RaidMath.isTouchingEntrance(
                playerX: back.x, playerZ: back.z, playerRadius: back.radius,
                startX: engine.world.startX, startZ: engine.world.startZ
            )
        )
        engine.command("leave", now: now)
        XCTAssertTrue(engine.isEnded)
        XCTAssertTrue(engine.log.contains { $0.contains("You leave the raid.") })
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

    private func standAgainstFido(_ engine: RaidSandboxEngine) -> TimeInterval {
        var now: TimeInterval = 1
        engine.setFacing(0)
        engine.setMove(dx: 1, dz: 0)
        for _ in 0..<2_000 {
            engine.tick(dt: 0.05, now: now)
            now += 0.05
            guard let player = engine.world.selfPlayer, let fido = engine.world.entity(id: "mob-3062") else {
                break
            }
            if RaidMath.circlesInMeleeReach(
                x1: player.x, z1: player.z, r1: player.radius,
                x2: fido.x, z2: fido.z, r2: fido.radius
            ) {
                break
            }
        }
        engine.setMove(dx: 0, dz: 0)
        faceFido(engine, now: now)
        return now
    }

    private func faceFido(_ engine: RaidSandboxEngine, now: TimeInterval) {
        guard let player = engine.world.selfPlayer, let fido = engine.world.entity(id: "mob-3062") else { return }
        engine.setFacing(RaidMath.facing(dx: fido.x - player.x, dz: fido.z - player.z))
        engine.tick(dt: 0, now: now)
    }

    private func standAgainstFountain(_ engine: RaidSandboxEngine) -> TimeInterval {
        guard let fountain = engine.world.entity(id: "item-3033") else {
            XCTFail("missing fountain")
            return 1
        }
        var now: TimeInterval = 1
        for _ in 0..<400 {
            walk(engine, towardX: 2, towardZ: 420, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
        }
        for _ in 0..<1600 {
            walk(engine, towardX: fountain.x, towardZ: 420, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
        }
        for _ in 0..<400 {
            walk(engine, towardX: fountain.x, towardZ: fountain.z, facing: true)
            engine.tick(dt: 0.05, now: now)
            now += 0.05
        }
        engine.setMove(dx: 0, dz: 0)
        faceFountain(engine, now: now)
        return now
    }

    private func faceFountain(_ engine: RaidSandboxEngine, now: TimeInterval) {
        guard let player = engine.world.selfPlayer, let fountain = engine.world.entity(id: "item-3033") else { return }
        engine.setFacing(RaidMath.facing(dx: fountain.x - player.x, dz: fountain.z - player.z))
        engine.tick(dt: 0, now: now)
    }

    private func walk(_ engine: RaidSandboxEngine, towardX: Double, towardZ: Double, facing: Bool) {
        guard let player = engine.world.selfPlayer else { return }
        let dx = towardX - player.x
        let dz = towardZ - player.z
        let length = hypot(dx, dz)
        if length < 1e-6 {
            engine.setMove(dx: 0, dz: 0)
            return
        }
        if facing {
            engine.setFacing(RaidMath.facing(dx: dx, dz: dz))
        }
        engine.setMove(dx: dx / length, dz: dz / length)
    }

    private func assertLiveCharactersSeparated(_ engine: RaidSandboxEngine, file: StaticString = #filePath, line: UInt = #line) {
        let live = engine.world.entities.filter(\.isSolidCharacter)
        for i in 0..<live.count {
            for j in (i + 1)..<live.count {
                let a = live[i]
                let b = live[j]
                let dist = RaidMath.distance(x1: a.x, z1: a.z, x2: b.x, z2: b.z)
                XCTAssertGreaterThanOrEqual(
                    dist,
                    a.radius + b.radius - 1e-6,
                    "\(a.label) overlapped \(b.label)",
                    file: file,
                    line: line
                )
            }
        }
        if let player = engine.world.selfPlayer {
            for item in engine.world.entities where item.isSolidBox {
                XCTAssertFalse(
                    RaidMath.circleOverlapsBox(
                        px: player.x, pz: player.z, radius: player.radius,
                        boxX: item.x, boxZ: item.z, halfExtent: item.radius
                    ),
                    "player overlapped \(item.label)",
                    file: file,
                    line: line
                )
            }
        }
    }

    private func assertEntranceSemicircle(
        startX: Double,
        startZ: Double,
        mapLength: Double,
        mapWidth: Double,
        wall: RaidPerimeterWall,
        inwardX: Double,
        inwardZ: Double,
        arcStart: Double,
        arcEnd: Double,
        apexX: Double,
        apexZ: Double,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(
            RaidMath.entranceMarkerWall(
                startX: startX, startZ: startZ, mapLength: mapLength, mapWidth: mapWidth
            ),
            wall,
            file: file,
            line: line
        )
        let center = RaidMath.entranceMarkerCenter(
            startX: startX, startZ: startZ,
            mapLength: mapLength, mapWidth: mapWidth,
            radius: RaidMath.entranceOuterRadius
        )
        XCTAssertEqual(center.x, startX, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(center.z, startZ, accuracy: 1e-9, file: file, line: line)

        let inward = RaidMath.entranceMarkerInwardNormal(wall: wall)
        XCTAssertEqual(inward.x, inwardX, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(inward.z, inwardZ, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(
            RaidMath.entranceMarkerFacing(wall: wall),
            RaidMath.facing(dx: inwardX, dz: inwardZ),
            accuracy: 1e-9,
            file: file,
            line: line
        )

        let arc = RaidMath.entranceMarkerArc(wall: wall)
        XCTAssertEqual(arc.start, arcStart, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(arc.end, arcEnd, accuracy: 1e-9, file: file, line: line)

        let mid = (arc.start + arc.end) / 2
        let apex = RaidMath.entranceMarkerPoint(startX: center.x, startZ: center.z, angle: mid)
        XCTAssertEqual(apex.x, apexX, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(apex.z, apexZ, accuracy: 1e-9, file: file, line: line)
        XCTAssertGreaterThanOrEqual(apex.x, -1e-9, file: file, line: line)
        XCTAssertLessThanOrEqual(apex.x, mapLength + 1e-9, file: file, line: line)
        XCTAssertGreaterThanOrEqual(apex.z, -1e-9, file: file, line: line)
        XCTAssertLessThanOrEqual(apex.z, mapWidth + 1e-9, file: file, line: line)

        let from = RaidMath.entranceMarkerPoint(startX: center.x, startZ: center.z, angle: arc.start)
        let to = RaidMath.entranceMarkerPoint(startX: center.x, startZ: center.z, angle: arc.end)
        switch wall {
        case .west:
            XCTAssertEqual(from.x, 0, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(to.x, 0, accuracy: 1e-9, file: file, line: line)
        case .east:
            XCTAssertEqual(from.x, mapLength, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(to.x, mapLength, accuracy: 1e-9, file: file, line: line)
        case .south:
            XCTAssertEqual(from.z, 0, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(to.z, 0, accuracy: 1e-9, file: file, line: line)
        case .north:
            XCTAssertEqual(from.z, mapWidth, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(to.z, mapWidth, accuracy: 1e-9, file: file, line: line)
        }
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

    func testFirstPersonEyeHeightScalesWithPlayerModelHeight() {
        XCTAssertEqual(RaidMath.firstPersonEyeHeight, 6.0 * 0.93, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.firstPersonEyeHeight(modelHeight: nil), 5.58, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.firstPersonEyeHeight(modelHeight: 6.0), 5.58, accuracy: 1e-9)
        let arissaEye = RaidMath.firstPersonEyeHeight(modelHeight: 6.2)
        XCTAssertEqual(arissaEye, 6.2 * 0.93, accuracy: 1e-9)
        let look = RaidMath.firstPersonLookTarget(
            playerX: 10, playerZ: 20, playerFacing: 0, orbitYaw: 0, pitch: 0, eyeHeight: arissaEye
        )
        XCTAssertEqual(look.y, arissaEye, accuracy: 1e-9)
    }

    func testPerimeterWallsAre15FeetAndCameraCanSeeOverThem() {
        XCTAssertEqual(RaidMath.perimeterWallHeight, 15.0, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.heightCap, 50.0, accuracy: 1e-9)
        let brick = RaidMath.brickWallRepeat(wallLength: 1000, wallHeight: RaidMath.perimeterWallHeight)
        XCTAssertEqual(brick.t, 5.0, accuracy: 1e-9)

        func occludes(_ wall: RaidPerimeterWall, _ near: Bool) -> Bool {
            // Camera is 10 ft outside; the player is either 2 ft or 40 ft inside.
            let inside = near ? 2.0 : 40.0
            var cx = 500.0, cz = 250.0, px = 500.0, pz = 250.0
            switch wall {
            case .west: cx = -10; px = inside
            case .east: cx = 1010; px = 1000 - inside
            case .south: cz = -10; pz = inside
            case .north: cz = 510; pz = 500 - inside
            }
            return RaidMath.perimeterWallOccludesPlayer(
                wall: wall, cameraX: cx, cameraZ: cz, playerX: px, playerZ: pz, cameraY: 50
            )
        }
        for wall in RaidPerimeterWall.allCases {
            XCTAssertTrue(occludes(wall, true), "\(wall)")
            XCTAssertFalse(occludes(wall, false), "\(wall)")
        }
        // Crossing at 20 ft: above the 15 ft wall, below the old 50 ft wall.
        XCTAssertFalse(RaidMath.perimeterWallOccludesPlayer(
            wall: .west, cameraX: -30, cameraZ: 250, playerX: 20, playerZ: 250, cameraY: 50
        ))
        XCTAssertTrue(RaidMath.perimeterWallOccludesPlayer(
            wall: .west, cameraX: -30, cameraZ: 250, playerX: 20, playerZ: 250, cameraY: 50, wallHeight: 50
        ))
        XCTAssertFalse(RaidMath.perimeterWallOccludesPlayer(
            wall: .west, cameraX: 8, cameraZ: 250, playerX: 20, playerZ: 250, cameraY: 5
        ))
    }

    func testThirdPersonCameraZoomLimitsRemainAbsolute() {
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.clampZoom(0.0001)), RaidMath.defaultThirdPersonRadius, accuracy: 1e-9)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: RaidMath.clampZoom(1000)), 20.0 / 3.0, accuracy: 1e-9)
        let pose = RaidMath.thirdPersonCameraPose(
            playerX: 0, playerZ: 0, playerFacing: 0, orbitYaw: 0,
            elevation: RaidMath.defaultOrbitPitch, zoom: RaidMath.defaultZoom
        )
        XCTAssertEqual(pose.y, 25, accuracy: 1e-9)
        XCTAssertEqual(atan2(pose.y - 3, hypot(pose.x, pose.z)), Double.pi / 4, accuracy: 1e-9)
    }

    func testCloseThirdPersonCameraStaysAboveFloorAndOutsidePlayer() {
        for zoom in [RaidMath.maxCameraZoom, 2.0, RaidMath.minCameraZoom] {
            for step in 0...20 {
                let lo = RaidMath.thirdPersonPitchMin
                let hi = RaidMath.thirdPersonPitchMax
                let elevation = lo + (hi - lo) * Double(step) / 20.0
                let pose = RaidMath.thirdPersonCameraPose(
                    playerX: 0, playerZ: 0, playerFacing: 0, orbitYaw: 0,
                    elevation: elevation, zoom: zoom
                )
                XCTAssertGreaterThanOrEqual(pose.y, 1.0)
                XCTAssertTrue(
                    hypot(pose.x, pose.z) > RaidMath.playerRadius || pose.y > 6.5,
                    "camera is inside the player at zoom \(zoom), elevation \(elevation)"
                )
            }
        }
        XCTAssertEqual(RaidMath.clampZoom(.nan), RaidMath.defaultZoom, accuracy: 1e-9)
    }

    @MainActor
    func testSessionZoomLimitsIndependentFirstPersonAndReset() {
        let session = RaidSession(playerName: "Nilgirian")
        defer { session.shutdown() }

        session.setZoom(0.1)
        XCTAssertEqual(session.zoom, 1.0, accuracy: 1e-9)
        session.setZoom(100)
        XCTAssertEqual(RaidMath.thirdPersonRadius(zoom: session.zoom), 20.0 / 3.0, accuracy: 1e-9)
        session.resetCamera()
        XCTAssertEqual(session.zoom, 1.0, accuracy: 1e-9)

        session.toggleCamera()
        session.setZoom(0.1)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: session.zoom), RaidMath.firstPersonHorizontalFOVMax, accuracy: 1e-9)
        session.setZoom(100)
        XCTAssertEqual(RaidMath.firstPersonHorizontalFOV(zoom: session.zoom), 45.0, accuracy: 1e-9)
        session.resetCamera()
        XCTAssertEqual(session.zoom, 1.0, accuracy: 1e-9)
    }

    func testSandboxLootLeavesCorpseOnFloorMarkedLooted() {
        let engine = RaidSandboxEngine(playerName: "Nilgirian")
        engine.setFacing(0)
        engine.setMove(dx: 1, dz: 0)

        var now: TimeInterval = 1
        for _ in 0..<800 {
            now += 0.05
            engine.tick(dt: 0.05, now: now)
            if let player = engine.world.selfPlayer, let fido = engine.world.entity(id: "mob-3062") {
                let gap = hypot(fido.x - player.x, fido.z - player.z) - (player.radius + fido.radius)
                if gap <= 1.0 { break }
            }
        }
        engine.setMove(dx: 0, dz: 0)
        engine.setTarget("mob-3062")

        var corpseId: String?
        for _ in 0..<20 {
            now += RaidMath.fightRoundInterval + 0.05
            engine.tick(dt: 0.05, now: now)
            engine.hotButton("attack", now: now)
            if let corpse = engine.world.entities.first(where: { $0.kind == .corpse }) {
                corpseId = corpse.id
                break
            }
        }
        guard let id = corpseId else {
            return XCTFail("expected fido to leave a corpse on death")
        }

        now += RaidMath.actionCadenceInterval + 0.05
        engine.tap(entityId: id, now: now)
        guard let remaining = engine.world.entity(id: id) else {
            return XCTFail("corpse should remain on the floor after looting")
        }
        XCTAssertTrue(remaining.isLooted)

        now += RaidMath.actionCadenceInterval + 0.05
        engine.tap(entityId: id, now: now)
        XCTAssertTrue(engine.log.last?.contains("already looted") == true)
    }
}
