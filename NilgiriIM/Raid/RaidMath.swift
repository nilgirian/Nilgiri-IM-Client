import Foundation
import simd

/// Perimeter walls of the raid room. Used to fade a wall that sits between camera and player.
enum RaidPerimeterWall: String, CaseIterable {
    case west
    case east
    case south
    case north
}

/// Phase 1 raid constants and 2D floor-plane math from `DESIGN.md` and `PROTOCOL.md`.
/// Distances are feet. Angles are radians (`0` faces `+x`, `π/2` faces `+z`).
enum RaidMath {
    static let playerRadius = 2.0
    static let playerHeight = 6.0
    static let itemHalfExtent = 1.0
    static let itemSize = 2.0
    static let meleeReach = 3.0
    static let aoeRadius = 25.0
    static let heightCap = 50.0
    /// Visual height of the four perimeter walls, feet. Independent of the map height cap.
    static let perimeterWallHeight = 15.0
    static let defaultMapLength = 1000.0
    static let defaultMapWidth = 500.0
    static let defaultTickHz = 25.0
    /// Default player speed (ft/s), matching the raid service. Walking and strafing use the same speed.
    static let walkSpeed = 12.0
    /// Speed advertised by the server in raid_init, or the default for older servers or invalid values.
    static func resolvedWalkSpeed(_ advertised: Double?) -> Double {
        guard let advertised, advertised.isFinite, advertised > 0 else { return walkSpeed }
        return advertised
    }
    /// Allowed prediction lead: speed x (about 170 ms RTT + two ticks). 3 ft at 12 ft/s and 25 Hz.
    static func predictionTolerance(speed: Double, tickHz: Double) -> Double {
        let hz = tickHz.isFinite && tickHz > 0 ? tickHz : defaultTickHz
        return speed * (0.17 + 2.0 / hz)
    }
    /// Default mob chase speed (ft/s), matching the raid service.
    static let mobWalkSpeed = 10.0
    /// Mob speed advertised by the server in raid_init, or the default for older servers or invalid values.
    static func resolvedMobWalkSpeed(_ advertised: Double?) -> Double {
        guard let advertised, advertised.isFinite, advertised > 0 else { return mobWalkSpeed }
        return advertised
    }
    /// Neo-Nilgiri `FightEvent.PULSE`: one fight round is `1,753 ms`.
    static let fightRoundInterval: TimeInterval = 1.753
    /// Character actions (drink, loot, pickup, cast, commands) share the fight-round cadence.
    static let actionCadenceInterval: TimeInterval = 1.753
    /// Kick wait / stun: three fight rounds (`5.259s`).
    static let kickStunDuration: TimeInterval = 1.753 * 3.0
    static let meleeRoundSeconds = fightRoundInterval
    static let bossMinRadius = 6.0
    static let npcDefaultRadius = 3.0
    static let npcDefaultHeight = 5.0
    static let bossDefaultHeight = 10.0
    static let coinHeight = 1.0
    static let fountainHeight = 3.0
    /// ±60° (120° total) forward wedge used for attacks, targeted skills, and object use.
    static let facingHalfAngle = Double.pi / 3
    /// Front quarter-slice (`[-π/4, +π/4]`) painted yellow on cylinders and cones.
    static let frontQuarterHalfAngle = Double.pi / 4
    /// Targeted heal/bless reach for another player.
    static let supportRange = 25.0
    /// Tank-style turn rate at full D-pad deflection, radians per second.
    static let turnRate = 2.2
    /// Camera-orbit yaw rate at full D-pad deflection, radians per second.
    static let orbitYawRate = 2.2
    /// Camera-orbit pitch rate at full D-pad deflection, radians per second.
    static let orbitPitchRate = 1.6
    static let defaultOrbitYaw = 0.0
    /// Default 3rd-person elevation: 45° (`π / 4`) above the floor.
    static let defaultOrbitPitch = Double.pi / 4
    static let defaultThirdPersonElevation = defaultOrbitPitch
    /// 1st-person looks straight ahead at the horizon.
    static let defaultFirstPersonYaw = 0.0
    static let defaultFirstPersonPitch = 0.0
    /// Eye height as a fraction of the player model's standing height (~5.6 ft for the 6 ft Paladin).
    static let firstPersonEyeHeightRatio = 0.93
    /// Default eye height used by the 1st-person camera when no model height is known, feet above the floor.
    static let firstPersonEyeHeight = playerHeight * firstPersonEyeHeightRatio
    /// ~8° behind-the-shoulder up to ~85° near top-down. Stay off the 90° pole.
    static let thirdPersonPitchMin = 0.14
    static let thirdPersonPitchMax = 1.48
    static let firstPersonPitchMin = -0.65
    static let firstPersonPitchMax = 0.65
    /// 3rd-person look target and hemisphere centre, feet above the floor.
    static let thirdPersonTargetY = 3.0
    /// Default hemisphere radius at `zoom = 1`. `R = 22 / sin(π/4) ≈ 31.1127 ft`.
    /// `3.0 + R * sin(π/4) = 25.0 ft` above the floor; horizontal distance is `22.0 ft`.
    static let defaultThirdPersonRadius = (25.0 - thirdPersonTargetY) / sin(Double.pi / 4)
    static let thirdPersonHemisphereRadius = defaultThirdPersonRadius
    /// Closest 3rd-person view is 3× closer than the former 20 ft minimum.
    static let thirdPersonRadiusMin = 20.0 / 3.0
    /// The default view is also the farthest 3rd-person view.
    static let thirdPersonRadiusMax = defaultThirdPersonRadius
    static let thirdPersonCameraHeightMin = 1.0
    static let thirdPersonCameraHeightMax = 250.0
    static let defaultZoom = 1.0
    /// 3rd-person radius = default radius / zoom. Zoom above 1 moves closer.
    static let minCameraZoom = defaultZoom
    static let maxCameraZoom = thirdPersonHemisphereRadius / thirdPersonRadiusMin
    static let wallOcclusionMargin = 0.5
    static let occludingWallOpacity = 0.25
    /// Default 1st-person horizontal FOV: 2× the former 75° view width (`2·atan(2·tan(37.5°)) ≈ 113.82°`).
    static let defaultFirstPersonHorizontalFOV = 2.0 * atan(2.0 * tan(37.5 * Double.pi / 180.0)) * 180.0 / Double.pi
    static let firstPersonHorizontalFOVMin = 45.0
    /// Widest 1st-person horizontal FOV: 2× the former 90° view width (`2·atan(2·tan(45°)) ≈ 126.87°`).
    static let firstPersonHorizontalFOVMax = 2.0 * atan(2.0 * tan(45.0 * Double.pi / 180.0)) * 180.0 / Double.pi
    static let defaultThirdPersonHorizontalFOV = 75.0
    /// Pointy-top hex flat-to-flat width, feet. Circumradius `r = width / √3`.
    static let hexFloorWidth = 6.0
    static let hexFloorCircumradius = hexFloorWidth / 3.0.squareRoot()
    /// Seamless hex tile: one hex wide, two staggered rows tall (`3 * r = √3 * width`).
    static let hexFloorTileWorldW = hexFloorWidth
    static let hexFloorTileWorldH = 3.0 * hexFloorCircumradius
    /// Running-bond brick, feet. Two staggered courses make one seamless wall tile.
    static let brickWidth = 4.0
    static let brickHeight = 1.5
    static let brickTileWorldW = brickWidth
    static let brickTileWorldH = brickHeight * 2
    /// Inner 5 ft-radius entrance semicircle. Touching this zone allows `leave`.
    static let entranceInnerRadius = 5.0
    /// Outer 20 ft-radius entrance semicircle, concentric with the inner zone.
    static let entranceOuterRadius = 20.0
    /// `START` within this many feet of a wall is treated as that entrance wall.
    static let entranceMarkerWallSlop = 0.5
    /// Ground marker sits this far above the hex floor to avoid z-fighting.
    static let entranceMarkerY = 0.04
    /// White fill inside the 5 ft semicircle, 50% opacity so the floor stays visible.
    static let entranceInnerOpacity = 0.50
    /// White fill at the 20 ft rim, 10% opacity.
    static let entranceOuterOpacity = 0.10

    static func clamp(_ value: Double, min lo: Double, max hi: Double) -> Double {
        Swift.min(Swift.max(value, lo), hi)
    }

    /// `SCNPlane` floor UVs: `S` follows plane width (`mapLength`), `T` follows plane height (`mapWidth`).
    /// Repeat counts that keep each hex `hexFloorWidth` across and the tile `√3 * width` tall.
    static func hexFloorRepeat(mapLength: Double, mapWidth: Double) -> (s: Double, t: Double) {
        (mapLength / hexFloorTileWorldW, mapWidth / hexFloorTileWorldH)
    }

    /// Vertical `SCNBox` faces map `S` along the face width and `T` along height.
    /// Repeat counts that keep each brick `brickWidth` × `brickHeight`.
    static func brickWallRepeat(wallLength: Double, wallHeight: Double) -> (s: Double, t: Double) {
        (wallLength / brickTileWorldW, wallHeight / brickTileWorldH)
    }

    /// Keep a circular (or box half-extent) spawn fully inside the map.
    static func clampSpawn(
        x: Double,
        z: Double,
        radius: Double,
        length: Double,
        width: Double
    ) -> (x: Double, z: Double) {
        let r = Swift.max(radius, 0)
        return (
            clamp(x, min: r, max: length - r),
            clamp(z, min: r, max: width - r)
        )
    }

    static func clampHeight(_ y: Double) -> Double {
        clamp(y, min: 0, max: heightCap)
    }

    static func clampColliderHeight(_ height: Double) -> Double {
        clamp(height, min: 0.1, max: heightCap)
    }

    static func distance(x1: Double, z1: Double, x2: Double, z2: Double) -> Double {
        hypot(x2 - x1, z2 - z1)
    }

    /// Surface gap between two circles. Negative when they overlap.
    static func circleSurfaceDistance(
        x1: Double, z1: Double, r1: Double,
        x2: Double, z2: Double, r2: Double
    ) -> Double {
        distance(x1: x1, z1: z1, x2: x2, z2: z2) - r1 - r2
    }

    static func circlesInMeleeReach(
        x1: Double, z1: Double, r1: Double,
        x2: Double, z2: Double, r2: Double
    ) -> Bool {
        circleSurfaceDistance(x1: x1, z1: z1, r1: r1, x2: x2, z2: z2, r2: r2) <= meleeReach
    }

    /// Axis-aligned `2×2 ft` box centred at `(boxX, boxZ)`.
    static func boxBounds(
        x: Double,
        z: Double,
        halfExtent: Double = itemHalfExtent
    ) -> (minX: Double, maxX: Double, minZ: Double, maxZ: Double) {
        (x - halfExtent, x + halfExtent, z - halfExtent, z + halfExtent)
    }

    /// Distance from a point to the closest point on the box. Zero when inside.
    static func pointToBoxDistance(
        px: Double,
        pz: Double,
        boxX: Double,
        boxZ: Double,
        halfExtent: Double = itemHalfExtent
    ) -> Double {
        let bounds = boxBounds(x: boxX, z: boxZ, halfExtent: halfExtent)
        let cx = clamp(px, min: bounds.minX, max: bounds.maxX)
        let cz = clamp(pz, min: bounds.minZ, max: bounds.maxZ)
        return distance(x1: px, z1: pz, x2: cx, z2: cz)
    }

    /// Player-circle to box surface gap, minus the player radius. Negative when overlapping.
    static func circleToBoxSurfaceDistance(
        px: Double,
        pz: Double,
        playerRadius: Double,
        boxX: Double,
        boxZ: Double,
        halfExtent: Double = itemHalfExtent
    ) -> Double {
        pointToBoxDistance(px: px, pz: pz, boxX: boxX, boxZ: boxZ, halfExtent: halfExtent) - playerRadius
    }

    static func circleInMeleeReachOfBox(
        px: Double,
        pz: Double,
        playerRadius: Double,
        boxX: Double,
        boxZ: Double,
        halfExtent: Double = itemHalfExtent
    ) -> Bool {
        circleToBoxSurfaceDistance(
            px: px, pz: pz, playerRadius: playerRadius,
            boxX: boxX, boxZ: boxZ, halfExtent: halfExtent
        ) <= meleeReach
    }

    static func circleOverlapsBox(
        px: Double,
        pz: Double,
        radius: Double,
        boxX: Double,
        boxZ: Double,
        halfExtent: Double = itemHalfExtent
    ) -> Bool {
        pointToBoxDistance(px: px, pz: pz, boxX: boxX, boxZ: boxZ, halfExtent: halfExtent) < radius
    }

    /// Push a circle out of a box, then re-clamp to the map.
    static func resolveCircleBox(
        px: Double,
        pz: Double,
        radius: Double,
        boxX: Double,
        boxZ: Double,
        halfExtent: Double = itemHalfExtent,
        length: Double,
        width: Double
    ) -> (x: Double, z: Double) {
        let bounds = boxBounds(x: boxX, z: boxZ, halfExtent: halfExtent)
        let closestX = clamp(px, min: bounds.minX, max: bounds.maxX)
        let closestZ = clamp(pz, min: bounds.minZ, max: bounds.maxZ)
        let dx = px - closestX
        let dz = pz - closestZ
        let dist = hypot(dx, dz)
        if dist >= radius {
            return clampSpawn(x: px, z: pz, radius: radius, length: length, width: width)
        }

        if dist > 1e-9 {
            let push = (radius - dist) / dist
            let pushed = clampSpawn(
                x: px + dx * push,
                z: pz + dz * push,
                radius: radius,
                length: length,
                width: width
            )
            if circleOverlapsBox(
                px: pushed.x, pz: pushed.z, radius: radius,
                boxX: boxX, boxZ: boxZ, halfExtent: halfExtent
            ) == false {
                return pushed
            }
        }

        // Centre is inside the box, or map clamping put the circle back into it.
        // Exit through a face whose in-map result no longer overlaps.
        let exits = [
            (x: bounds.minX - radius, z: pz),
            (x: bounds.maxX + radius, z: pz),
            (x: px, z: bounds.minZ - radius),
            (x: px, z: bounds.maxZ + radius)
        ]
        var best: (x: Double, z: Double)?
        var bestDistance = Double.infinity
        for exit in exits {
            let clamped = clampSpawn(
                x: exit.x, z: exit.z, radius: radius, length: length, width: width
            )
            if circleOverlapsBox(
                px: clamped.x, pz: clamped.z, radius: radius,
                boxX: boxX, boxZ: boxZ, halfExtent: halfExtent
            ) {
                continue
            }
            let moved = distance(x1: px, z1: pz, x2: clamped.x, z2: clamped.z)
            if moved < bestDistance {
                bestDistance = moved
                best = clamped
            }
        }
        if let best {
            return best
        }
        return clampSpawn(x: px, z: pz, radius: radius, length: length, width: width)
    }

    /// Push a circle out of another circle so the surfaces no longer overlap, then re-clamp to the map.
    static func resolveCircleCircle(
        px: Double,
        pz: Double,
        radius: Double,
        otherX: Double,
        otherZ: Double,
        otherRadius: Double,
        length: Double,
        width: Double
    ) -> (x: Double, z: Double) {
        let minDist = Swift.max(radius, 0) + Swift.max(otherRadius, 0)
        let dx = px - otherX
        let dz = pz - otherZ
        let dist = hypot(dx, dz)
        if dist >= minDist {
            return clampSpawn(x: px, z: pz, radius: radius, length: length, width: width)
        }

        if dist > 1e-9 {
            let push = (minDist - dist) / dist
            let pushed = clampSpawn(
                x: px + dx * push,
                z: pz + dz * push,
                radius: radius,
                length: length,
                width: width
            )
            let pushedDist = distance(x1: pushed.x, z1: pushed.z, x2: otherX, z2: otherZ)
            if pushedDist + 1e-9 >= minDist {
                return pushed
            }
        }

        // Centres coincide, or map clamping put the mover back into the other circle.
        // Exit along an axis whose in-map result clears the obstacle.
        let exits = [
            (x: otherX + minDist, z: pz),
            (x: otherX - minDist, z: pz),
            (x: px, z: otherZ + minDist),
            (x: px, z: otherZ - minDist)
        ]
        var best: (x: Double, z: Double)?
        var bestDistance = Double.infinity
        for exit in exits {
            let clamped = clampSpawn(
                x: exit.x, z: exit.z, radius: radius, length: length, width: width
            )
            let cleared = distance(x1: clamped.x, z1: clamped.z, x2: otherX, z2: otherZ)
            if cleared + 1e-9 < minDist {
                continue
            }
            let moved = distance(x1: px, z1: pz, x2: clamped.x, z2: clamped.z)
            if moved < bestDistance {
                bestDistance = moved
                best = clamped
            }
        }
        if let best {
            return best
        }
        return clampSpawn(x: px, z: pz, radius: radius, length: length, width: width)
    }

    /// Apply a displacement, then resolve solid boxes, solid circles, and map bounds.
    /// Several passes let a mover slide around a character or object instead of clipping through.
    static func resolveMovement(
        x: Double,
        z: Double,
        dx: Double,
        dz: Double,
        radius: Double,
        boxes: [(x: Double, z: Double, halfExtent: Double)],
        circles: [(x: Double, z: Double, radius: Double)],
        length: Double,
        width: Double,
        passes: Int = 3
    ) -> (x: Double, z: Double) {
        var next = moveWithBounds(
            x: x, z: z, dx: dx, dz: dz,
            radius: radius, length: length, width: width
        )
        let iterations = Swift.max(passes, 1)
        for _ in 0..<iterations {
            for box in boxes {
                next = resolveCircleBox(
                    px: next.x, pz: next.z, radius: radius,
                    boxX: box.x, boxZ: box.z, halfExtent: box.halfExtent,
                    length: length, width: width
                )
            }
            for circle in circles {
                next = resolveCircleCircle(
                    px: next.x, pz: next.z, radius: radius,
                    otherX: circle.x, otherZ: circle.z, otherRadius: circle.radius,
                    length: length, width: width
                )
            }
            next = clampSpawn(x: next.x, z: next.z, radius: radius, length: length, width: width)
        }
        return next
    }

    /// Keep a mover inside the map after applying a displacement.
    static func moveWithBounds(
        x: Double,
        z: Double,
        dx: Double,
        dz: Double,
        radius: Double,
        length: Double,
        width: Double
    ) -> (x: Double, z: Double) {
        clampSpawn(x: x + dx, z: z + dz, radius: radius, length: length, width: width)
    }

    /// Player radius touches `START` when the centre is within `radius` of that point.
    static func radiusTouchesStart(
        px: Double,
        pz: Double,
        radius: Double,
        startX: Double,
        startZ: Double
    ) -> Bool {
        distance(x1: px, z1: pz, x2: startX, z2: startZ) <= radius + 1e-9
    }

    /// White entrance alpha at `distance` feet from `START`.
    /// Solid `0.50` through the 5 ft inner radius, then a linear fade to `0.10` at 20 ft.
    static func entranceMarkerAlpha(distance: Double) -> Double {
        if distance <= entranceInnerRadius {
            return entranceInnerOpacity
        }
        if distance > entranceOuterRadius {
            return 0
        }
        let span = entranceOuterRadius - entranceInnerRadius
        let t = (distance - entranceInnerRadius) / span
        return entranceInnerOpacity + t * (entranceOuterOpacity - entranceInnerOpacity)
    }

    /// Player cylinder touches or overlaps the 5 ft entrance semicircle.
    static func isTouchingEntrance(
        playerX: Double,
        playerZ: Double,
        playerRadius: Double,
        startX: Double,
        startZ: Double
    ) -> Bool {
        distance(x1: playerX, z1: playerZ, x2: startX, z2: startZ)
            <= entranceInnerRadius + playerRadius + 1e-9
    }

    /// Semicircle centre sits on `START` so the flat edge is flush with the entrance wall.
    static func entranceMarkerCenter(
        startX: Double,
        startZ: Double,
        mapLength: Double,
        mapWidth: Double,
        radius _: Double = entranceOuterRadius
    ) -> (x: Double, z: Double) {
        (
            clamp(startX, min: 0, max: mapLength),
            clamp(startZ, min: 0, max: mapWidth)
        )
    }

    /// Entrance wall for a raid `START`. West, then east, south, north when the
    /// point sits within `slop` of more than one wall. Falls back to the nearest wall.
    static func entranceMarkerWall(
        startX: Double,
        startZ: Double,
        mapLength: Double = defaultMapLength,
        mapWidth: Double = defaultMapWidth,
        slop: Double = entranceMarkerWallSlop
    ) -> RaidPerimeterWall {
        if startX <= slop { return .west }
        if startX >= mapLength - slop { return .east }
        if startZ <= slop { return .south }
        if startZ >= mapWidth - slop { return .north }

        let nearest: [(RaidPerimeterWall, Double)] = [
            (.west, startX),
            (.east, mapLength - startX),
            (.south, startZ),
            (.north, mapWidth - startZ)
        ]
        return nearest.min(by: { $0.1 < $1.1 })?.0 ?? .west
    }

    /// Unit normal from the entrance wall into the room.
    static func entranceMarkerInwardNormal(wall: RaidPerimeterWall) -> (x: Double, z: Double) {
        switch wall {
        case .west: return (1, 0)
        case .east: return (-1, 0)
        case .south: return (0, 1)
        case .north: return (0, -1)
        }
    }

    /// Facing of the semicircle arch. Matches `entranceMarkerInwardNormal`.
    static func entranceMarkerFacing(wall: RaidPerimeterWall) -> Double {
        let inward = entranceMarkerInwardNormal(wall: wall)
        return facing(dx: inward.x, dz: inward.z)
    }

    /// World-facing arc of the entrance semicircle. West wall (Room 1202) is `[-π/2, +π/2]` toward `+X`.
    static func entranceMarkerArc(wall: RaidPerimeterWall) -> (start: Double, end: Double) {
        switch wall {
        case .west: return (-.pi / 2, .pi / 2)
        case .east: return (.pi / 2, 3 * .pi / 2)
        case .south: return (0, .pi)
        case .north: return (.pi, 2 * .pi)
        }
    }

    /// Point on the entrance semicircle at `angle` (`0` faces `+X`, `π/2` faces `+Z`).
    static func entranceMarkerPoint(
        startX: Double,
        startZ: Double,
        angle: Double,
        radius: Double = entranceOuterRadius
    ) -> (x: Double, z: Double) {
        (startX + radius * cos(angle), startZ + radius * sin(angle))
    }

    static func facing(dx: Double, dz: Double) -> Double {
        atan2(dz, dx)
    }

    /// Camera look direction on the XZ plane. `yaw = 0` looks down the room toward `+x`.
    static func cameraForward(yaw: Double) -> (x: Double, z: Double) {
        (cos(yaw), sin(yaw))
    }

    /// Right-handed SceneKit: `right = forward × up`. Looking along `+x`, right is `+z`.
    static func cameraRight(yaw: Double) -> (x: Double, z: Double) {
        let forward = cameraForward(yaw: yaw)
        return (-forward.z, forward.x)
    }

    /// Map D-pad `(padX, padY)` into world `(dx, dz)`.
    /// `padY > 0` is Up (camera forward); `padX > 0` is Right (camera right).
    static func cameraRelativeMove(
        padX: Double,
        padY: Double,
        cameraYaw: Double
    ) -> (dx: Double, dz: Double) {
        let forward = cameraForward(yaw: cameraYaw)
        let right = cameraRight(yaw: cameraYaw)
        return (
            padY * forward.x + padX * right.x,
            padY * forward.z + padX * right.z
        )
    }

    /// Walk / backpedal along `facing`. `padY > 0` is Up (forward); `padY < 0` is Down (backpedal).
    /// Facing itself is unchanged so Down keeps the yellow front pointed at a mob.
    static func facingRelativeMove(padY: Double, facing: Double) -> (dx: Double, dz: Double) {
        let throttle = clamp(padY, min: -1, max: 1)
        return (throttle * cos(facing), throttle * sin(facing))
    }

    /// Steer `facing` with D-pad Left/Right. `padX > 0` is Right and increases facing
    /// toward `+Z` from `+X` (`+turnRate * dt`). `padX < 0` is Left and decreases facing.
    static func steerFacing(
        facing: Double,
        padX: Double,
        dt: Double,
        turnRate: Double = turnRate
    ) -> Double {
        wrapAngle(facing + turnRate * clamp(padX, min: -1, max: 1) * dt)
    }

    /// Combined tank steering: turn first, then walk / backpedal along the new facing.
    static func applyTankSteer(
        facing: Double,
        padX: Double,
        padY: Double,
        dt: Double,
        turnRate: Double = turnRate
    ) -> (facing: Double, dx: Double, dz: Double) {
        applyTankSteerAndStrafe(
            facing: facing,
            padX: padX,
            padY: padY,
            strafe: 0,
            dt: dt,
            turnRate: turnRate
        )
    }

    /// Lateral step without turning. `strafe > 0` is Right.
    /// Right-handed SceneKit: looking along `+X` (`facing = 0`), Right is `+Z`
    /// `(-sin, cos)` and Left is `-Z` `(sin, -cos)`. Facing itself is unchanged.
    static func facingRelativeStrafe(strafe: Double, facing: Double) -> (dx: Double, dz: Double) {
        let amount = clamp(strafe, min: -1, max: 1)
        return (amount * -sin(facing), amount * cos(facing))
    }

    /// Tank steer, then add a facing-relative strafe. Strafe never writes `facing`.
    static func applyTankSteerAndStrafe(
        facing: Double,
        padX: Double,
        padY: Double,
        strafe: Double,
        dt: Double,
        turnRate: Double = turnRate
    ) -> (facing: Double, dx: Double, dz: Double) {
        let nextFacing = steerFacing(facing: facing, padX: padX, dt: dt, turnRate: turnRate)
        let walk = facingRelativeMove(padY: padY, facing: nextFacing)
        let side = facingRelativeStrafe(strafe: strafe, facing: nextFacing)
        let combined = normalizeMove(dx: walk.dx + side.dx, dz: walk.dz + side.dz)
        return (nextFacing, combined.dx, combined.dz)
    }

    /// Look yaw for a camera locked behind the player. `orbitYaw = 0` looks along `playerFacing`.
    static func lockedCameraLookYaw(playerFacing: Double, orbitYaw: Double) -> Double {
        wrapAngle(playerFacing + orbitYaw)
    }

    /// Room-North heading from `START` toward the boss's initial position.
    /// Defaults to `0` (`+X`) when no boss is present or the two points coincide.
    static func roomNorthHeading(
        startX: Double,
        startZ: Double,
        bossX: Double?,
        bossZ: Double?
    ) -> Double {
        guard let bossX, let bossZ else { return 0 }
        let dx = bossX - startX
        let dz = bossZ - startZ
        if hypot(dx, dz) < 1e-9 {
            return 0
        }
        return atan2(dz, dx)
    }

    /// Screen-space clockwise rotation for an upward-pointing North needle.
    /// SceneKit yaw increases clockwise, so `northHeading - cameraLookYaw`:
    /// looking at the boss yields `0` (needle up); turning right swings the needle left.
    static func compassNeedleAngle(northHeading: Double, cameraLookYaw: Double) -> Double {
        wrapAngle(northHeading - cameraLookYaw)
    }

    /// Position yaw of the 3rd-person camera. `playerFacing + π + orbitYaw` sits behind the player.
    static func lockedCameraPositionYaw(playerFacing: Double, orbitYaw: Double) -> Double {
        wrapAngle(playerFacing + .pi + orbitYaw)
    }

    /// Floor-plane offset from the player to the 3rd-person camera at `distance`.
    static func thirdPersonCameraOffset(
        playerFacing: Double,
        orbitYaw: Double,
        distance: Double
    ) -> (x: Double, z: Double) {
        let yaw = lockedCameraPositionYaw(playerFacing: playerFacing, orbitYaw: orbitYaw)
        return (cos(yaw) * distance, sin(yaw) * distance)
    }

    static func clampZoom(_ zoom: Double) -> Double {
        guard zoom.isFinite else { return zoom == .infinity ? maxCameraZoom : defaultZoom }
        return clamp(zoom, min: minCameraZoom, max: maxCameraZoom)
    }

    /// 1st-person pinch controls FOV independently of the 3rd-person orbit distance.
    static func clampFirstPersonZoom(_ zoom: Double) -> Double {
        guard zoom.isFinite else { return defaultZoom }
        return clamp(
            zoom,
            min: defaultFirstPersonHorizontalFOV / firstPersonHorizontalFOVMax,
            max: defaultFirstPersonHorizontalFOV / firstPersonHorizontalFOVMin
        )
    }

    /// Hemisphere radius. Default `zoom = 1` yields `R ≈ 31.1127 ft`.
    static func thirdPersonRadius(zoom: Double) -> Double {
        thirdPersonHemisphereRadius / clampZoom(zoom)
    }

    /// Default 3rd-person camera height above the floor, feet.
    static func defaultThirdPersonCameraHeight() -> Double {
        thirdPersonCameraPose(
            playerX: 0,
            playerZ: 0,
            playerFacing: 0,
            orbitYaw: defaultOrbitYaw,
            elevation: defaultOrbitPitch,
            zoom: defaultZoom
        ).y
    }

    /// 1st-person eye height for the local player's actual standing model height, feet above the floor.
    static func firstPersonEyeHeight(modelHeight: Double?) -> Double {
        guard let modelHeight, modelHeight.isFinite, modelHeight > 0 else {
            return firstPersonEyeHeight
        }
        return modelHeight * firstPersonEyeHeightRatio
    }

    /// 1st-person look target. `pitch = 0` looks straight ahead at eye height.
    static func firstPersonLookTarget(
        playerX: Double,
        playerZ: Double,
        playerFacing: Double,
        orbitYaw: Double,
        pitch: Double,
        lookDistance: Double = 20,
        eyeHeight: Double = firstPersonEyeHeight
    ) -> (x: Double, y: Double, z: Double) {
        let lookYaw = lockedCameraLookYaw(playerFacing: playerFacing, orbitYaw: orbitYaw)
        let clamped = clampOrbitPitch(pitch, firstPerson: true)
        return (
            playerX + cos(lookYaw) * lookDistance,
            eyeHeight + tan(clamped) * lookDistance,
            playerZ + sin(lookYaw) * lookDistance
        )
    }

    /// Camera pose on the hemisphere centred at `(playerX, thirdPersonTargetY, playerZ)`.
    static func thirdPersonCameraPose(
        playerX: Double,
        playerZ: Double,
        playerFacing: Double,
        orbitYaw: Double,
        elevation: Double,
        zoom: Double
    ) -> (x: Double, y: Double, z: Double) {
        let radius = thirdPersonRadius(zoom: zoom)
        let elevation = clampOrbitPitch(elevation, firstPerson: false)
        let horizontal = radius * cos(elevation)
        let y = clamp(thirdPersonTargetY + radius * sin(elevation), min: thirdPersonCameraHeightMin, max: thirdPersonCameraHeightMax)
        let yaw = lockedCameraPositionYaw(playerFacing: playerFacing, orbitYaw: orbitYaw)
        return (
            playerX + cos(yaw) * horizontal,
            y,
            playerZ + sin(yaw) * horizontal
        )
    }

    /// True when the camera-to-player segment crosses this perimeter wall and the wall hides the player.
    /// Without `cameraY`, only the horizontal crossing is tested.
    static func perimeterWallOccludesPlayer(
        wall: RaidPerimeterWall,
        cameraX: Double,
        cameraZ: Double,
        playerX: Double,
        playerZ: Double,
        mapLength: Double = defaultMapLength,
        mapWidth: Double = defaultMapWidth,
        margin: Double = wallOcclusionMargin,
        cameraY: Double? = nil,
        wallHeight: Double = perimeterWallHeight
    ) -> Bool {
        let crosses: Bool
        let cameraOut: Double
        let playerOut: Double
        switch wall {
        case .west:
            crosses = cameraX < margin && playerX >= 0
            cameraOut = -cameraX
            playerOut = -playerX
        case .east:
            crosses = cameraX > mapLength - margin && playerX <= mapLength
            cameraOut = cameraX - mapLength
            playerOut = playerX - mapLength
        case .south:
            crosses = cameraZ < margin && playerZ >= 0
            cameraOut = -cameraZ
            playerOut = -playerZ
        case .north:
            crosses = cameraZ > mapWidth - margin && playerZ <= mapWidth
            cameraOut = cameraZ - mapWidth
            playerOut = playerZ - mapWidth
        }
        guard crosses else { return false }
        guard let cameraY, cameraY.isFinite else { return true }
        let span = cameraOut - playerOut
        guard span > 1e-9 else { return cameraY <= wallHeight }
        // Check the lowest sight line, from the camera to the player's feet.
        let t = Swift.min(Swift.max(-playerOut / span, 0), 1)
        return cameraY * t <= wallHeight
    }

    /// 1st-person horizontal FOV. Default zoom yields ~113.82° (2× the former 75° view width).
    static func firstPersonHorizontalFOV(zoom: Double) -> Double {
        clamp(
            defaultFirstPersonHorizontalFOV / max(zoom, 1e-6),
            min: firstPersonHorizontalFOVMin,
            max: firstPersonHorizontalFOVMax
        )
    }

    static func clampOrbitPitch(_ pitch: Double, firstPerson: Bool) -> Double {
        if firstPerson {
            return clamp(pitch, min: firstPersonPitchMin, max: firstPersonPitchMax)
        }
        return clamp(pitch, min: thirdPersonPitchMin, max: thirdPersonPitchMax)
    }

    /// D-pad camera-orbit: Left/Right change `orbitYaw`, Up/Down change `orbitPitch`.
    /// Player movement stays zero while this mode is active.
    static func applyCameraOrbit(
        padX: Double,
        padY: Double,
        orbitYaw: Double,
        orbitPitch: Double,
        dt: Double,
        firstPerson: Bool,
        yawRate: Double = orbitYawRate,
        pitchRate: Double = orbitPitchRate
    ) -> (orbitYaw: Double, orbitPitch: Double) {
        let nextYaw = wrapAngle(orbitYaw + yawRate * clamp(padX, min: -1, max: 1) * dt)
        let nextPitch = clampOrbitPitch(
            orbitPitch + pitchRate * clamp(padY, min: -1, max: 1) * dt,
            firstPerson: firstPerson
        )
        return (nextYaw, nextPitch)
    }

    /// Zero-roll SceneKit camera transform. Cameras look down local `-Z`, so
    /// column 2 is `-forward`. Right-handed: `right × up = -forward`, det `+1`.
    static func makeLevelCameraTransform(
        from position: SIMD3<Float>,
        to target: SIMD3<Float>
    ) -> simd_float4x4 {
        var forward = target - position
        let forwardLength = simd_length(forward)
        if forwardLength < 1e-8 {
            forward = SIMD3<Float>(0, 0, -1)
        } else {
            forward /= forwardLength
        }

        let worldUp = SIMD3<Float>(0, 1, 0)
        var right = simd_cross(forward, worldUp)
        // Vertical look makes `forward × worldUp` vanish; pick a fallback axis.
        if simd_length_squared(right) < 1e-10 {
            right = simd_cross(forward, SIMD3<Float>(0, 0, 1))
            if simd_length_squared(right) < 1e-10 {
                right = SIMD3<Float>(1, 0, 0)
            }
        }
        right = simd_normalize(right)
        let up = simd_cross(right, forward)

        return simd_float4x4(columns: (
            SIMD4<Float>(right, 0),
            SIMD4<Float>(up, 0),
            SIMD4<Float>(-forward, 0),
            SIMD4<Float>(position, 1)
        ))
    }

    /// SceneKit `eulerAngles.y = θ` rotates local `+X` to `(cos θ, 0, −sin θ)`.
    /// Facing `(cos facing, 0, sin facing)` therefore needs `θ = −facing`.
    static func sceneKitYaw(facing: Double) -> Double {
        -facing
    }

    /// World XZ direction of local `+X` after a SceneKit Y rotation of `yaw`.
    static func worldDirection(sceneKitYaw yaw: Double) -> (x: Double, z: Double) {
        (cos(yaw), -sin(yaw))
    }

    static func wrapAngle(_ radians: Double) -> Double {
        var angle = radians
        while angle > .pi { angle -= 2 * .pi }
        while angle < -.pi { angle += 2 * .pi }
        return angle
    }

    /// True when `target` lies inside the forward facing arc. Same-point / self always succeeds.
    static func isFacing(
        fromX: Double,
        fromZ: Double,
        facing: Double,
        targetX: Double,
        targetZ: Double,
        halfAngleRadians: Double = facingHalfAngle
    ) -> Bool {
        let dx = targetX - fromX
        let dz = targetZ - fromZ
        if hypot(dx, dz) < 1e-9 {
            return true
        }
        let delta = wrapAngle(atan2(dz, dx) - facing)
        return abs(delta) <= halfAngleRadians + 1e-9
    }

    static func normalizeMove(dx: Double, dz: Double) -> (dx: Double, dz: Double) {
        let clampedX = clamp(dx, min: -1, max: 1)
        let clampedZ = clamp(dz, min: -1, max: 1)
        let length = hypot(clampedX, clampedZ)
        if length > 1 {
            return (clampedX / length, clampedZ / length)
        }
        return (clampedX, clampedZ)
    }

    static func inAoERange(
        x1: Double, z1: Double,
        x2: Double, z2: Double,
        radius: Double = aoeRadius
    ) -> Bool {
        distance(x1: x1, z1: z1, x2: x2, z2: z2) <= radius
    }

    /// Liang–Barsky / slab test. True when the closed segment hits the AABB.
    static func segmentIntersectsBox(
        x1: Double, z1: Double,
        x2: Double, z2: Double,
        boxX: Double, boxZ: Double,
        halfExtent: Double = itemHalfExtent
    ) -> Bool {
        let bounds = boxBounds(x: boxX, z: boxZ, halfExtent: halfExtent)
        var t0 = 0.0
        var t1 = 1.0
        let dx = x2 - x1
        let dz = z2 - z1

        func clip(p: Double, q: Double) -> Bool {
            if abs(p) < 1e-12 {
                return q >= 0
            }
            let r = q / p
            if p < 0 {
                if r > t1 { return false }
                if r > t0 { t0 = r }
            } else {
                if r < t0 { return false }
                if r < t1 { t1 = r }
            }
            return true
        }

        if clip(p: -dx, q: x1 - bounds.minX) == false { return false }
        if clip(p: dx, q: bounds.maxX - x1) == false { return false }
        if clip(p: -dz, q: z1 - bounds.minZ) == false { return false }
        if clip(p: dz, q: bounds.maxZ - z1) == false { return false }
        return t0 <= t1
    }

    /// Open segment from caster centre to target centre. Endpoint boxes that only
    /// contain the caster or the target do not count as blockers.
    static func hasLineOfSight(
        fromX: Double,
        fromZ: Double,
        toX: Double,
        toZ: Double,
        blockers: [(x: Double, z: Double, halfExtent: Double)]
    ) -> Bool {
        for blocker in blockers {
            let hits = segmentIntersectsBox(
                x1: fromX, z1: fromZ,
                x2: toX, z2: toZ,
                boxX: blocker.x, boxZ: blocker.z,
                halfExtent: blocker.halfExtent
            )
            if hits == false { continue }
            let fromInside = pointToBoxDistance(
                px: fromX, pz: fromZ,
                boxX: blocker.x, boxZ: blocker.z,
                halfExtent: blocker.halfExtent
            ) <= 1e-9
            let toInside = pointToBoxDistance(
                px: toX, pz: toZ,
                boxX: blocker.x, boxZ: blocker.z,
                halfExtent: blocker.halfExtent
            ) <= 1e-9
            if fromInside || toInside { continue }
            // Treat a graze that only touches an endpoint as clear: shrink the
            // segment slightly so a box sitting on the target centre still blocks
            // a third party, while the caster/target standing on a box edge does not.
            let inset = 0.02
            let dist = distance(x1: fromX, z1: fromZ, x2: toX, z2: toZ)
            if dist < 1e-9 { return true }
            let ux = (toX - fromX) / dist
            let uz = (toZ - fromZ) / dist
            let openHit = segmentIntersectsBox(
                x1: fromX + ux * inset, z1: fromZ + uz * inset,
                x2: toX - ux * inset, z2: toZ - uz * inset,
                boxX: blocker.x, boxZ: blocker.z,
                halfExtent: blocker.halfExtent
            )
            if openHit { return false }
        }
        return true
    }

    /// Default maximum nameplate line length, in characters.
    static let nameplateMaxLineLength = 22

    /// Undo the MUD's fixed-width nameplate wrap (`RaidMessages.wrapEvery`, a newline
    /// inserted after every 12th character, even mid-word). Those newlines are removed
    /// outright, because they were inserted rather than replacing a space, so a split
    /// word is rejoined and a newline placed before a space leaves that single space.
    static func undoFixedWidthWrap(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    /// Wrap a floating nameplate to `maxLineLength` characters.
    /// Server-inserted fixed-width newlines are removed first, then lines break only at
    /// word boundaries. A single word longer than `maxLineLength` is hard-broken.
    /// Leading and trailing whitespace is trimmed.
    static func wrapNameplate(_ text: String, maxLineLength: Int = RaidMath.nameplateMaxLineLength) -> [String] {
        let limit = Swift.max(maxLineLength, 1)
        let trimmed = undoFixedWidthWrap(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return [""]
        }

        var lines: [String] = []
        var current = ""

        func flush() {
            if current.isEmpty == false {
                lines.append(current)
                current = ""
            }
        }

        func appendHardBroken(_ token: String) {
            var remaining = token
            while remaining.count > limit {
                flush()
                let split = remaining.index(remaining.startIndex, offsetBy: limit)
                lines.append(String(remaining[..<split]))
                remaining = String(remaining[split...])
            }
            current = remaining
        }

        for word in trimmed.split(whereSeparator: \.isWhitespace).map(String.init) {
            if word.count > limit {
                appendHardBroken(word)
                continue
            }
            if current.isEmpty {
                current = word
                continue
            }
            let candidate = current + " " + word
            if candidate.count <= limit {
                current = candidate
            } else {
                flush()
                current = word
            }
        }
        flush()
        return lines.isEmpty ? [""] : lines
    }
}
