import XCTest
import SceneKit
import simd
@testable import NilgiriIM

final class RaidCharacterAnimationTests: XCTestCase {
    private func entity(
        kind: RaidEntityKind,
        modelId: String,
        flags: [String] = [],
        id: String = "e"
    ) -> RaidEntity {
        RaidEntity(
            id: id,
            kind: kind,
            label: "x",
            keyword: nil,
            x: 0, y: 0, z: 0,
            facing: 0,
            radius: 2,
            height: 6,
            modelId: modelId,
            animState: .idle,
            flags: flags
        )
    }

    func testModelChoice() {
        func model(_ kind: RaidEntityKind, _ modelId: String, sex: String? = nil, flags: [String] = [], id: String = "e", sandbox: Bool = false) -> RaidCharacterModel? {
            var e = entity(kind: kind, modelId: modelId, flags: flags, id: id)
            e.sex = sex
            return RaidCharacterModels.model(for: e, sandbox: sandbox)
        }
        XCTAssertEqual(model(.player, "player_human"), .paladin)
        XCTAssertEqual(model(.player, "player_human", sex: "male"), .paladin)
        XCTAssertEqual(model(.player, "player_human", sex: "female"), .arissa)
        XCTAssertEqual(model(.player, "player_human", sex: "Female"), .arissa)
        XCTAssertEqual(model(.player, "player_human", sex: "neutral"), .paladin)
        XCTAssertEqual(model(.player, "player_female"), .arissa)
        XCTAssertEqual(model(.player, "player_female", sex: "male"), .paladin)
        XCTAssertEqual(model(.player, "player_human", sex: "female", sandbox: true), .paladin)
        XCTAssertEqual(model(.mob, "npc_fido"), .genericNPC)
        XCTAssertEqual(model(.mob, "boss_spider", flags: [RaidFlag.boss]), .genericNPC)
        XCTAssertEqual(model(.corpse, "npc_fido"), .genericNPC)
        XCTAssertEqual(model(.corpse, "corpse", sex: "female", id: "corpse-42"), .arissa)
        XCTAssertNil(model(.item, "item_coin"))
    }

    func testSexDecodesFromWire() throws {
        let json = """
        {"id":"p1","kind":"player","label":"A","x":0,"z":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":[],"sex":"female"}
        """
        let dto = try JSONDecoder().decode(RaidEntityDTO.self, from: Data(json.utf8))
        XCTAssertEqual(dto.sex, "female")
        XCTAssertEqual(dto.asEntity().sex, "female")
        let plain = json.replacingOccurrences(of: "female", with: "male")
        let none = try JSONDecoder().decode(RaidEntityDTO.self, from: Data(plain.utf8))
        XCTAssertEqual(none.sex, "male")
    }

    func testUniformScaleAndBossSize() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let units = RaidCharacterModels.unitsPerMeter
        XCTAssertEqual(1.73 * units, 6, accuracy: 1e-4)
        let paladin = try XCTUnwrap(library.makeInstance(.paladin))
        XCTAssertEqual(paladin.restHeight * units, 6, accuracy: 0.1)
        if let arissa = library.makeInstance(.arissa) {
            XCTAssertEqual(arissa.restHeight * units, 6.2, accuracy: 0.25)
        }
        if let npc = library.makeInstance(.genericNPC) {
            XCTAssertEqual(npc.restHeight * units, 8.3, accuracy: 0.4)
        }
        var boss = entity(kind: .mob, modelId: "boss_spider", flags: [RaidFlag.boss])
        boss.height = 10
        XCTAssertEqual(RaidCharacterModels.sizeMultiplier(boss), 2)
        var corpse = entity(kind: .corpse, modelId: "boss_spider", id: "corpse-16004")
        corpse.height = 10
        corpse.vnum = 16004
        XCTAssertEqual(RaidCharacterModels.sizeMultiplier(corpse), 2)
        var fido = entity(kind: .mob, modelId: "npc_fido")
        fido.height = 5
        XCTAssertEqual(RaidCharacterModels.sizeMultiplier(fido), 1)
    }

    func testGenericNpcDeathLift() {
        for clip in RaidClip.deathVariants {
            let end = RaidCharacterModels.genericDeathEndY[clip] ?? 0
            XCTAssertLessThan(end, -0.4)
            XCTAssertEqual(end + RaidCharacterModels.deathLift(model: .genericNPC, clip: clip, time: 3, duration: 3), 0, accuracy: 1e-5)
            XCTAssertEqual(RaidCharacterModels.deathLift(model: .genericNPC, clip: clip, time: 0, duration: 3), 0)
            XCTAssertEqual(RaidCharacterModels.deathLift(model: .genericNPC, clip: clip, time: 1.5, duration: 3), 0)
            XCTAssertEqual(RaidCharacterModels.deathLift(model: .paladin, clip: clip, time: 3, duration: 3), 0)
        }
        XCTAssertEqual(RaidCharacterModels.deathLift(model: .genericNPC, clip: .idle, time: 1, duration: 1), 0)
    }

    func testMaterialsAreNonMetalAndLit() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        for model in RaidCharacterModel.allCases {
            let instance = try XCTUnwrap(library.makeInstance(model), "missing model \(model.rawValue)")
            let summary = RaidCharacterModels.inspectMaterialTextures(in: instance.root)
            XCTAssertGreaterThan(summary.totalMaterials, 0, model.rawValue)
            XCTAssertEqual(summary.diffuseBound, summary.totalMaterials, "diffuse missing on \(model.rawValue)")
            XCTAssertEqual(summary.normalBound, summary.totalMaterials, "normal missing on \(model.rawValue)")
            instance.root.enumerateHierarchy { node, _ in
                for material in node.geometry?.materials ?? [] {
                    XCTAssertEqual((material.metalness.contents as? NSNumber)?.doubleValue ?? -1, 0, model.rawValue)
                    XCTAssertNotNil(material.diffuse.contents, model.rawValue)
                    XCTAssertEqual(material.diffuse.intensity, RaidCharacterModels.diffuseBoost, accuracy: 1e-4, model.rawValue)
                    XCTAssertNotNil(material.emission.contents, model.rawValue)
                    XCTAssertEqual(material.emission.intensity, RaidCharacterModels.emissionBoost, accuracy: 1e-4, model.rawValue)
                    XCTAssertNil(material.shaderModifiers, model.rawValue)
                }
            }
        }
    }

    func testSandboxHeightReferenceDisabledByDefault() throws {
        XCTAssertFalse(RaidSceneController.SHOW_SANDBOX_HEIGHT_REFERENCE)
        let controller = RaidSceneController()
        controller.playMode = .sandbox
        let player = RaidEntity(
            id: "p1", kind: .player, label: "Hero", keyword: nil,
            x: 10, y: 0, z: 20, facing: 0, radius: 2, height: 6,
            modelId: "player_human", animState: .idle, flags: []
        )
        let mob = RaidEntity(
            id: "m1", kind: .mob, label: "Guard", keyword: "guard",
            x: 20, y: 0, z: 20, facing: 0, radius: 2.5, height: 5,
            modelId: "npc_guard", animState: .idle, flags: []
        )
        let world = RaidWorld(
            raidId: "r1", roomId: 1202, selfId: "p1", initiatorId: "p1",
            map: RaidMapInfo(length: 100, width: 100, heightCap: 50, mapId: nil),
            startX: 10, startZ: 20, roomNorthHeading: 0, tickHz: 20, tick: 1,
            entities: [player, mob], targetedId: nil, aoeVisual: nil
        )
        controller.apply(world: world)
        for id in ["p1", "m1"] {
            let node = try XCTUnwrap(controller.scene.rootNode.childNode(withName: "entity:\(id)", recursively: true))
            let ref = node.childNode(withName: "heightRef", recursively: false)
            XCTAssertTrue(ref == nil || ref?.isHidden == true)
        }
    }

    func testBundledAssetsLoad() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        for clip in RaidClip.allCases {
            let data = try XCTUnwrap(library.clip(clip), "missing clip \(clip.rawValue)")
            XCTAssertGreaterThan(data.duration, 0.1, clip.rawValue)
            XCTAssertNotNil(data.tracks[RaidRetargeter.hips], clip.rawValue)
            XCTAssertGreaterThanOrEqual(data.tracks.count, 60, clip.rawValue)
        }
        let paladin = try XCTUnwrap(library.makeInstance(.paladin))
        let arissa = try XCTUnwrap(library.makeInstance(.arissa))
        XCTAssertEqual(paladin.restHeight, 1.725, accuracy: 0.05)
        XCTAssertEqual(arissa.restHeight, 1.79, accuracy: 0.06)
        XCTAssertNotNil(arissa.bones["mixamorig_Head"])
        // generic_npc is optional until it is exported; if present it must load.
        if RaidCharacterLibrary.characterURL(.genericNPC, bundle: Bundle(for: RaidSceneController.self)) != nil {
            XCTAssertNotNil(library.makeInstance(.genericNPC))
        }
    }

    /// Retargeting keeps each character's own rest pose: a clip pose equal to the Paladin rest
    /// maps to the target rest, so Arissa is not pulled toward the Paladin's rest (thumbs, feet).
    func testRetargetPreservesTargetRest() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let arissa = try XCTUnwrap(library.makeInstance(.arissa))
        let source = try XCTUnwrap(library.sourceRest())
        let out = arissa.retargeter.retarget(source)
        var checked = 0
        for (bone, rest) in arissa.retargeter.targetRest {
            guard let mapped = out[bone], source[bone] != nil else { continue }
            let angle = simd_angle(mapped.rotation * rest.rotation.inverse)
            XCTAssertLessThan(angle, 0.001, bone)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 50)

        // Absolute playback (no retarget) would differ on Arissa's thumbs and feet.
        var maxDiff: Float = 0
        for bone in ["mixamorig_LeftHandThumb1", "mixamorig_RightFoot", "mixamorig_LeftFoot"] {
            guard let s = source[bone], let t = arissa.retargeter.targetRest[bone] else { continue }
            maxDiff = max(maxDiff, simd_angle(s.rotation * t.rotation.inverse))
        }
        XCTAssertGreaterThan(maxDiff, 0.15, "rest poses should differ; otherwise retargeting is moot")
    }

    /// Paladin retarget is identity: its rest equals the source rest.
    func testPaladinRetargetIsIdentity() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let paladin = try XCTUnwrap(library.makeInstance(.paladin))
        let walk = try XCTUnwrap(library.clip(.walk))
        let pose = walk.sample(at: walk.duration * 0.5)
        let out = paladin.retargeter.retarget(pose)
        for (bone, p) in pose {
            guard let o = out[bone] else { continue }
            XCTAssertLessThan(simd_angle(o.rotation * p.rotation.inverse), 0.001, bone)
        }
    }

    /// Sampled clip values must be real bone transforms (a bad NSValue decode produced ~1e17).
    func testClipSamplesAreSane() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        for clip in RaidClip.allCases {
            let data = try XCTUnwrap(library.clip(clip))
            for time in [0.0, data.duration * 0.5, data.duration] {
                let hips = try XCTUnwrap(data.sample(at: time)[RaidRetargeter.hips])
                XCTAssertLessThan(simd_length(hips.position), 200, "\(clip.rawValue) hips \(hips.position)")
                XCTAssertGreaterThan(hips.position.y, 5, "\(clip.rawValue) hips \(hips.position)")
                XCTAssertEqual(simd_length(hips.rotation.vector), 1, accuracy: 0.01)
            }
        }
    }

    /// Both characters stay upright through walk, idle, melee, and strafe, and lie down at the end of death.
    func testPosesAreUprightAndDeathLiesDown() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        for model in [RaidCharacterModel.paladin, .arissa] {
            for clip in [RaidClip.idle, .walk, .melee, .strafeLeft, .spellCast] {
                let character = try XCTUnwrap(library.makeInstance(model))
                let data = try XCTUnwrap(library.clip(clip))
                character.apply(pose: character.retargeter.retarget(data.sample(at: data.duration * 0.5)))
                let head = try XCTUnwrap(character.bones["mixamorig_Head"])
                let foot = try XCTUnwrap(character.bones["mixamorig_LeftFoot"])
                XCTAssertGreaterThan(head.worldPosition.y - foot.worldPosition.y, 1.0, "\(model.rawValue) \(clip.rawValue)")
                XCTAssertLessThan(abs(head.worldPosition.x), 3)
            }
            let character = try XCTUnwrap(library.makeInstance(model))
            let death = try XCTUnwrap(library.clip(.death))
            character.apply(pose: character.retargeter.retarget(death.sample(at: death.duration)))
            let head = try XCTUnwrap(character.bones["mixamorig_Head"])
            XCTAssertLessThan(head.worldPosition.y, 0.6, "\(model.rawValue) death end")
        }
    }

    private func observation(
        dt: Double = 1.0 / 60.0,
        speed: Double = 0,
        angle: Double = 0,
        moving: Bool = false,
        state: RaidAnimState = .idle,
        dead: Bool = false,
        hp: Double? = 100
    ) -> RaidAnimationObservation {
        RaidAnimationObservation(dt: dt, speed: speed, moveAngle: angle, isMoving: moving, animState: state, isDead: dead, hp: hp)
    }

    func testLocomotionSelection() {
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: observation()), .idle)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: observation(speed: 24, angle: 0, moving: true)), .walk)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: observation(speed: 24, angle: .pi, moving: true)), .walk)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: observation(speed: 24, angle: .pi / 2, moving: true)), .strafeRight)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: observation(speed: 24, angle: -.pi / 2, moving: true)), .strafeLeft)
    }

    func testStateMachineOneShotsAndDeath() {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        var picks: [Int] = []
        let animator = RaidCharacterAnimator { count in
            picks.append(count)
            return count - 1
        }
        animator.update(observation(), library: library)
        XCTAssertEqual(animator.current, .idle)

        animator.update(observation(speed: 24, moving: true, state: .walk), library: library)
        XCTAssertEqual(animator.current, .walk)

        animator.update(observation(speed: 24, angle: .pi / 2, moving: true, state: .walk), library: library)
        XCTAssertEqual(animator.current, .strafeRight)

        animator.update(observation(state: .attack), library: library)
        XCTAssertEqual(animator.current, .melee02)
        XCTAssertTrue(animator.oneShotActive)

        // Finish the swing: returns to idle.
        for _ in 0..<400 { animator.update(observation(), library: library) }
        XCTAssertEqual(animator.current, .idle)
        XCTAssertFalse(animator.oneShotActive)

        animator.update(observation(state: .cast), library: library)
        XCTAssertEqual(animator.current, .spellCast)
        for _ in 0..<400 { animator.update(observation(), library: library) }

        animator.update(observation(hp: 80), library: library)
        XCTAssertEqual(animator.current, .hitReaction02)

        animator.update(observation(dead: true, hp: 0), library: library)
        XCTAssertTrue(RaidClip.deathVariants.contains(animator.current))
        for _ in 0..<600 { animator.update(observation(dead: true, hp: 0), library: library) }
        let duration = library.clip(animator.current)?.duration ?? -1
        XCTAssertEqual(animator.currentTime, duration, accuracy: 1e-6)
        XCTAssertTrue(animator.dead)
        XCTAssertEqual(picks.filter { $0 == 3 }.count, 1)
    }

    func testCorpseStartsAtLastDeathFrame() {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let animator = RaidCharacterAnimator { _ in 0 }
        animator.update(observation(dead: true, hp: nil), library: library)
        XCTAssertTrue(animator.dead)
        XCTAssertEqual(animator.current, .death)
        XCTAssertEqual(animator.currentTime, library.clip(.death)?.duration ?? -1, accuracy: 1e-6)
    }

    func testNewlySpawnedCorpsePlaysDeathFromStartAndHoldsEnd() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let animator = RaidCharacterAnimator(randomIndex: { _ in 1 })
        animator.update(
            RaidAnimationObservation(
                dt: 0, speed: 0, moveAngle: 0, isMoving: false,
                animState: .death, isDead: true, hp: 0, playDeathFromStart: true
            ),
            library: library
        )
        XCTAssertEqual(animator.current, .death02)
        XCTAssertEqual(animator.currentTime, 0, accuracy: 1e-6)
        XCTAssertFalse(animator.isFading)

        let duration = try XCTUnwrap(library.clip(.death02)?.duration)
        XCTAssertGreaterThan(duration, 0.5)
        animator.update(
            RaidAnimationObservation(
                dt: 0.2, speed: 0, moveAngle: 0, isMoving: false,
                animState: .death, isDead: true, hp: 0
            ),
            library: library
        )
        XCTAssertEqual(animator.currentTime, 0.2, accuracy: 1e-6)

        for _ in 0..<40 {
            animator.update(
                RaidAnimationObservation(
                    dt: 0.2, speed: 0, moveAngle: 0, isMoving: false,
                    animState: .death, isDead: true, hp: 0
                ),
                library: library
            )
        }
        XCTAssertEqual(animator.current, .death02)
        XCTAssertEqual(animator.currentTime, duration, accuracy: 1e-6)
    }

    func testCharacterBoundingBoxesCoverStandingHeight() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        for model in RaidCharacterModel.allCases {
            let instance = try XCTUnwrap(library.makeInstance(model))
            let (minB, maxB) = instance.root.boundingBox
            let boxHeight = maxB.y - minB.y
            XCTAssertGreaterThan(boxHeight, 1.5, "\(model.rawValue) bounding box height \(boxHeight) is too small")
        }
    }

    func testLiveMotionSmootherInterpolatesBetween25HzTicksWithoutIdleJitter() {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let smoother = RaidEntityMotionSmoother()
        let animator = RaidCharacterAnimator { _ in 0 }
        let tickInterval = 1.0 / 25.0 // 40 ms server ticks
        let renderDt = 1.0 / 60.0     // 16.67 ms display frames
        let walkSpeed = RaidMath.walkSpeed // 12 ft/s

        // Initial tick at t = 0
        smoother.ingest(id: "p1", x: 10, z: 250, facing: 0, now: 0, tickInterval: tickInterval, interpolate: true)
        var serverX = 10.0
        var nextServerTick = tickInterval
        var previousRenderX = 10.0
        var walkedFrames = 0

        // Simulate 0.6s of walking straight along +X at 12 ft/s: 25 Hz server ticks, 60 Hz renders.
        for frame in 1...36 {
            let now = Double(frame) * renderDt
            if now + 1e-9 >= nextServerTick {
                serverX += walkSpeed * tickInterval
                nextServerTick += tickInterval
            }
            smoother.ingest(id: "p1", x: serverX, z: 250, facing: 0, now: now, tickInterval: tickInterval, interpolate: true)
            let motion = smoother.sample(
                id: "p1",
                fallbackX: serverX,
                fallbackZ: 250,
                animState: .walk,
                isFallen: false,
                now: now,
                tickInterval: tickInterval,
                interpolate: true
            )
            // Position advances monotonically without jumping backward.
            XCTAssertGreaterThanOrEqual(motion.x, previousRenderX - 1e-6)
            previousRenderX = motion.x

            animator.update(
                RaidAnimationObservation(
                    dt: renderDt,
                    speed: motion.speed,
                    moveAngle: motion.moveAngle,
                    isMoving: motion.isMoving,
                    animState: .walk,
                    isDead: false,
                    hp: 100
                ),
                library: library
            )
            if frame >= 4 {
                XCTAssertTrue(motion.isMoving, "frame \(frame) should stay moving between 25 Hz ticks")
                XCTAssertEqual(animator.current, .walk, "frame \(frame) must not flip back to idle")
                // Speed stays near authored walkSpeed (no 2.4x hyper-speed spike).
                XCTAssertEqual(motion.speed, walkSpeed, accuracy: walkSpeed * 0.35)
                walkedFrames += 1
            }
        }
        XCTAssertGreaterThan(walkedFrames, 30)
        // Walk clip time actually progresses smoothly through the cycle instead of resetting to 0.
        XCTAssertGreaterThan(animator.currentTime, 0.10)
        XCTAssertEqual(animator.current, .walk)

        // Stop moving: after hold window (~120 ms), transitions cleanly to idle.
        let stopAt = 36 * renderDt + 0.20
        smoother.ingest(id: "p1", x: serverX, z: 250, facing: 0, now: stopAt, tickInterval: tickInterval, interpolate: true)
        let stopped = smoother.sample(
            id: "p1",
            fallbackX: serverX,
            fallbackZ: 250,
            animState: .idle,
            isFallen: false,
            now: stopAt,
            tickInterval: tickInterval,
            interpolate: true
        )
        XCTAssertFalse(stopped.isMoving)
        XCTAssertEqual(stopped.x, serverX, accuracy: 1e-6)
    }

    func testLiveMotionSmootherSnapsOnLargeTeleport() {
        let smoother = RaidEntityMotionSmoother()
        smoother.ingest(id: "p1", x: 10, z: 250, facing: 0, now: 0, tickInterval: 0.04, interpolate: true)
        smoother.ingest(id: "p1", x: 500, z: 250, facing: 0, now: 0.04, tickInterval: 0.04, interpolate: true)
        let motion = smoother.sample(
            id: "p1", fallbackX: 500, fallbackZ: 250, animState: .idle, isFallen: false,
            now: 0.05, tickInterval: 0.04, interpolate: true
        )
        XCTAssertEqual(motion.x, 500, accuracy: 1e-6)
        XCTAssertFalse(motion.isMoving)
    }

    func testLiveMotionSmootherWithJittery25HzTicksIsMonotonicAndBlendsCorrections() {
        let smoother = RaidEntityMotionSmoother()
        let tickInterval = 1.0 / 25.0
        let renderDt = 1.0 / 60.0
        let walkSpeed = RaidMath.walkSpeed
        let dirX = cos(0.6)
        let dirZ = sin(0.6)

        // Realistic jittery arrival gaps around 40 ms (25..56 ms) for 25 Hz server ticks.
        let arrivalGaps: [TimeInterval] = [
            0.028, 0.052, 0.034, 0.048, 0.025, 0.056, 0.040, 0.033, 0.049, 0.036,
            0.045, 0.031, 0.050, 0.038, 0.042, 0.029, 0.054, 0.037, 0.043, 0.040
        ]
        var tickTimes: [TimeInterval] = []
        var accum: TimeInterval = 0
        for gap in arrivalGaps {
            accum += gap
            tickTimes.append(accum)
        }

        var serverX = 10.0
        var serverZ = 250.0
        smoother.ingest(id: "p1", x: serverX, z: serverZ, facing: 0.6, now: 0, tickInterval: tickInterval, interpolate: true)

        var nextTickIndex = 0
        var prevProj = serverX * dirX + serverZ * dirZ
        let totalFrames = Int(ceil((accum + 0.05) / renderDt))
        for frame in 1...totalFrames {
            let now = Double(frame) * renderDt
            while nextTickIndex < tickTimes.count && now + 1e-9 >= tickTimes[nextTickIndex] {
                serverX += walkSpeed * tickInterval * dirX
                serverZ += walkSpeed * tickInterval * dirZ
                smoother.ingest(
                    id: "p1",
                    x: serverX,
                    z: serverZ,
                    facing: 0.6,
                    now: tickTimes[nextTickIndex],
                    tickInterval: tickInterval,
                    interpolate: true
                )
                nextTickIndex += 1
            }
            let motion = smoother.sample(
                id: "p1",
                fallbackX: serverX,
                fallbackZ: serverZ,
                animState: .walk,
                isFallen: false,
                now: now,
                tickInterval: tickInterval,
                interpolate: true
            )
            let proj = motion.x * dirX + motion.z * dirZ
            XCTAssertGreaterThanOrEqual(proj, prevProj - 1e-6, "Backward step at frame \(frame)")
            prevProj = proj
        }

        // Small server correction (< 20 ft) blends over the segment instead of snapping in 1 frame.
        let correctionTime = accum + 0.15
        let settled = smoother.sample(
            id: "p1", fallbackX: serverX, fallbackZ: serverZ,
            animState: .idle, isFallen: false, now: correctionTime,
            tickInterval: tickInterval, interpolate: true
        )
        let correctedX = settled.x - 2.0
        smoother.ingest(id: "p1", x: correctedX, z: settled.z, facing: 0.6, now: correctionTime, tickInterval: tickInterval, interpolate: true)
        let mid = smoother.sample(
            id: "p1", fallbackX: correctedX, fallbackZ: settled.z,
            animState: .idle, isFallen: false, now: correctionTime + 0.02,
            tickInterval: tickInterval, interpolate: true
        )
        XCTAssertLessThan(mid.x, settled.x - 0.1)
        XCTAssertGreaterThan(mid.x, correctedX + 0.1)

        // Teleport / respawn (>= 20 ft) still hard-snaps immediately.
        let snapTime = correctionTime + 0.10
        smoother.ingest(id: "p1", x: correctedX + 25.0, z: settled.z, facing: 0.6, now: snapTime, tickInterval: tickInterval, interpolate: true)
        let snapped = smoother.sample(
            id: "p1", fallbackX: correctedX + 25.0, fallbackZ: settled.z,
            animState: .idle, isFallen: false, now: snapTime,
            tickInterval: tickInterval, interpolate: true
        )
        XCTAssertEqual(snapped.x, correctedX + 25.0, accuracy: 1e-6)
    }

    func testLiveThirdPersonCameraTracksSmoothedPlayerWithoutRelativeSnap() throws {
        let controller = RaidSceneController()
        controller.playMode = .live
        controller.cameraMode = .thirdPerson

        var world = RaidWorld.room1202Sandbox(playerName: "Sin")
        world.tickHz = 25
        let playerId = world.selfId
        guard var player = world.selfPlayer else {
            XCTFail("Missing selfPlayer")
            return
        }
        player.x = 10
        player.z = 250
        player.facing = 0
        player.animState = .walk
        world.replace(player)

        let tickInterval = 1.0 / 25.0
        let renderDt = 1.0 / 60.0
        let walkSpeed = RaidMath.walkSpeed
        controller.apply(world: world, now: 0)

        let initialPlayer = try XCTUnwrap(controller.displayedPosition(forEntityId: playerId))
        let initialOffsetX = controller.cameraNode.position.x - initialPlayer.x
        let initialOffsetY = controller.cameraNode.position.y - initialPlayer.y
        let initialOffsetZ = controller.cameraNode.position.z - initialPlayer.z

        var nextServerTick = tickInterval
        var prevX = initialPlayer.x
        for frame in 1...40 {
            let now = Double(frame) * renderDt
            if now + 1e-9 >= nextServerTick {
                player.x += walkSpeed * tickInterval
                world.tick += 1
                world.replace(player)
                controller.apply(world: world, now: now)
                nextServerTick += tickInterval
            } else {
                controller.renderLiveFrame(now: now)
            }
            let pos = try XCTUnwrap(controller.displayedPosition(forEntityId: playerId))
            XCTAssertGreaterThanOrEqual(pos.x, prevX - 1e-4, "Player moved backward at frame \(frame)")
            prevX = pos.x

            // Camera must stay locked to the smoothed player position with zero tick-to-tick snap.
            XCTAssertEqual(controller.cameraNode.position.x - pos.x, initialOffsetX, accuracy: 1e-3, "Camera X drifted relative to player at frame \(frame)")
            XCTAssertEqual(controller.cameraNode.position.y - pos.y, initialOffsetY, accuracy: 1e-3, "Camera Y drifted relative to player at frame \(frame)")
            XCTAssertEqual(controller.cameraNode.position.z - pos.z, initialOffsetZ, accuracy: 1e-3, "Camera Z drifted relative to player at frame \(frame)")
        }
    }

    func testGaitPlaybackRateMatchesGroundSpeedToClipNaturalSpeed() {
        // rate = ground speed / natural clip speed.
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 4.8, naturalSpeed: 4.8), 1.0, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 6.0, naturalSpeed: 4.8), 1.25, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 7.2, naturalSpeed: 4.8), 1.5, accuracy: 1e-9)
        // Clamped to 0.6...3.0.
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 1.0, naturalSpeed: 4.8), 0.6, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 12.0, naturalSpeed: 4.8), 2.5, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 14.4, naturalSpeed: 4.8), 3.0, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 24.0, naturalSpeed: 4.8), 3.0, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 0, naturalSpeed: 4.8), 1.0, accuracy: 1e-9)

        // Per model, and boss size doubles the stride.
        XCTAssertEqual(RaidGait.naturalWalkSpeed(for: .paladin), 4.8, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.naturalWalkSpeed(for: .arissa), 5.0, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.naturalWalkSpeed(for: .genericNPC), 4.2, accuracy: 1e-9)
        XCTAssertEqual(RaidGait.naturalWalkSpeed(for: .genericNPC, sizeMultiplier: 2), 8.4, accuracy: 1e-9)
        // Full server walk speed (12 ft/s) matches the feet for every model without hitting the cap.
        for model: RaidCharacterModel in [.paladin, .arissa, .genericNPC] {
            let natural = RaidGait.naturalWalkSpeed(for: model)
            let rate = RaidGait.playbackRate(groundSpeed: 12, naturalSpeed: natural)
            XCTAssertEqual(rate * natural, 12, accuracy: 1e-9, model.rawValue)
        }
    }

    func testWalkClipRateFollowsGroundSpeedAndSmoothsChanges() {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let animator = RaidCharacterAnimator { _ in 0 }
        let dt = 1.0 / 60.0
        func walk(_ speed: Double) -> RaidAnimationObservation {
            RaidAnimationObservation(
                dt: dt, speed: speed, moveAngle: 0, isMoving: true, animState: .walk, isDead: false, hp: 100,
                naturalWalkSpeed: RaidGait.paladinWalk, naturalStrafeSpeed: RaidGait.paladinStrafe
            )
        }
        animator.update(walk(6.0), library: library)
        XCTAssertEqual(animator.current, .walk)
        // Right after starting, the rate eases up from 1 rather than jumping.
        XCTAssertLessThan(animator.playbackRate, 1.25)
        for _ in 0..<90 { animator.update(walk(6.0), library: library) }
        XCTAssertEqual(animator.playbackRate, 1.25, accuracy: 0.01)

        // Clip time advances at the playback rate.
        let before = animator.currentTime
        animator.update(walk(6.0), library: library)
        var advanced = animator.currentTime - before
        if advanced < 0 { advanced += library.clip(.walk)?.duration ?? 0 }
        XCTAssertEqual(advanced, dt * 1.25, accuracy: 0.002)

        // Speed halving lowers the rate smoothly, without overshoot.
        var previous = animator.playbackRate
        for _ in 0..<90 {
            animator.update(walk(3.0), library: library)
            XCTAssertLessThanOrEqual(animator.playbackRate, previous + 1e-9)
            previous = animator.playbackRate
        }
        XCTAssertEqual(animator.playbackRate, 0.625, accuracy: 0.01)

        // Full server walk speed (12 ft/s) matches the feet.
        for _ in 0..<90 { animator.update(walk(12.0), library: library) }
        XCTAssertEqual(animator.playbackRate, 2.5, accuracy: 0.01)

        // Faster movement is capped at 3.0.
        for _ in 0..<90 { animator.update(walk(24.0), library: library) }
        XCTAssertEqual(animator.playbackRate, 3.0, accuracy: 0.01)
    }

    func testMeleeSerialTriggersAttackClipOverIdleAndWalkAndRepeatsDuringCombat() throws {
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidSceneController.self))
        let animator = RaidCharacterAnimator { _ in 0 }
        let dt = 1.0 / 60.0
        let meleeDuration = try XCTUnwrap(library.clip(.melee)?.duration)
        XCTAssertGreaterThan(meleeDuration, 0.3)

        // Seed initial idle frame.
        animator.update(
            RaidAnimationObservation(dt: dt, speed: 0, moveAngle: 0, isMoving: false, animState: .idle, isDead: false, hp: 100, meleeSerial: 0),
            library: library
        )
        XCTAssertEqual(animator.current, .idle)

        // First combat round: meleeSerial increments while server sets animState = .attack.
        animator.update(
            RaidAnimationObservation(dt: dt, speed: 0, moveAngle: 0, isMoving: false, animState: .attack, isDead: false, hp: 100, meleeSerial: 1),
            library: library
        )
        XCTAssertEqual(animator.current, .melee)
        XCTAssertTrue(animator.oneShotActive)

        // Walk and idle observations must not override the active melee swing before it completes.
        for _ in 0..<5 {
            animator.update(
                RaidAnimationObservation(dt: dt, speed: 12, moveAngle: 0, isMoving: true, animState: .walk, isDead: false, hp: 100, meleeSerial: 1),
                library: library
            )
            XCTAssertEqual(animator.current, .melee)
            XCTAssertTrue(animator.oneShotActive)
        }
        for _ in 0..<5 {
            animator.update(
                RaidAnimationObservation(dt: dt, speed: 0, moveAngle: 0, isMoving: false, animState: .idle, isDead: false, hp: 100, meleeSerial: 1),
                library: library
            )
            XCTAssertEqual(animator.current, .melee)
        }

        // Advance past the clip duration while animState stays .attack: returns to idle between rounds.
        for _ in 0..<180 {
            animator.update(
                RaidAnimationObservation(dt: dt, speed: 0, moveAngle: 0, isMoving: false, animState: .attack, isDead: false, hp: 100, meleeSerial: 1),
                library: library
            )
        }
        XCTAssertEqual(animator.current, .idle)
        XCTAssertFalse(animator.oneShotActive)

        // Second combat round: animState is STILL .attack, but meleeSerial increments -> plays melee again.
        animator.update(
            RaidAnimationObservation(dt: dt, speed: 0, moveAngle: 0, isMoving: false, animState: .attack, isDead: false, hp: 100, meleeSerial: 2),
            library: library
        )
        XCTAssertEqual(animator.current, .melee)
        XCTAssertTrue(animator.oneShotActive)
        XCTAssertLessThan(animator.currentTime, 0.1)

        // Death still overrides active melee swings and ignores further meleeSerial increments.
        animator.update(
            RaidAnimationObservation(dt: dt, speed: 0, moveAngle: 0, isMoving: false, animState: .death, isDead: true, hp: 0, meleeSerial: 3),
            library: library
        )
        XCTAssertTrue(animator.dead)
        XCTAssertTrue(RaidClip.deathVariants.contains(animator.current))
    }

    @MainActor
    func testLiveCombatEventsIncrementMeleeAndCastSerialsForPlayersAndNPCs() throws {
        let store = RaidLogStore()
        let session = RaidSession(playerName: "Nilgirian", logStore: store)
        defer { session.shutdown() }

        let initJson = """
        {"type":"raid_init","raid_id":"raid-fight-1","room_id":1202,"self_id":"player-1","initiator_id":"player-1",
         "map":{"length":1000,"width":500,"height_cap":50},"start":{"x":0,"z":250},"tick_hz":25,
         "entities":[
           {"id":"player-1","kind":"player","label":"Nilgirian","x":10,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":["initiator"],"hp":100,"max_hp":100},
           {"id":"mob-1","kind":"mob","label":"a beastly fido","x":15,"y":0,"z":250,"facing":3.1416,"radius":2,"height":5,"model_id":"npc_fido","anim_state":"idle","flags":[],"hp":50,"max_hp":50}
         ]}
        """
        session.receiveInboundForTesting(try RaidWire.decodeInbound(initJson))
        XCTAssertEqual(session.world.meleeSerial["player-1"] ?? 0, 0)
        XCTAssertEqual(session.world.meleeSerial["mob-1"] ?? 0, 0)

        // combat_hit and combat_miss events increment meleeSerial for both player and NPC.
        let hitJson = #"{"type":"event","kind":"combat_hit","source_id":"player-1","target_id":"mob-1","damage":12,"hit":true}"#
        let missJson = #"{"type":"event","kind":"combat_miss","source_id":"mob-1","target_id":"player-1","damage":0,"hit":false}"#
        session.receiveInboundForTesting(try RaidWire.decodeInbound(hitJson))
        session.receiveInboundForTesting(try RaidWire.decodeInbound(missJson))
        XCTAssertEqual(session.world.meleeSerial["player-1"], 1)
        XCTAssertEqual(session.world.meleeSerial["mob-1"], 1)

        // Top-level combat_result frame also increments meleeSerial.
        let combatResultJson = #"{"type":"combat_result","raid_id":"raid-fight-1","hits":[{"source_id":"player-1","target_id":"mob-1","damage":9,"hit":true}]}"#
        session.receiveInboundForTesting(try RaidWire.decodeInbound(combatResultJson))
        XCTAssertEqual(session.world.meleeSerial["player-1"], 2)

        // Spell events increment castSerial.
        let spellJson = #"{"type":"event","kind":"spell","source_id":"player-1","spell":"bless"}"#
        let aoeJson = #"{"type":"event","kind":"spell_aoe","source_id":"mob-1","spell":"fireball","radius":25,"hit_ids":["player-1"]}"#
        session.receiveInboundForTesting(try RaidWire.decodeInbound(spellJson))
        session.receiveInboundForTesting(try RaidWire.decodeInbound(aoeJson))
        XCTAssertEqual(session.world.castSerial["player-1"], 1)
        XCTAssertEqual(session.world.castSerial["mob-1"], 1)

        // state_tick anim_state edge (including "melee" synonym) increments meleeSerial.
        let tickJson = """
        {"type":"state_tick","raid_id":"raid-fight-1","tick":2,"t":0.08,
         "entities":[
           {"id":"player-1","kind":"player","label":"Nilgirian","x":10,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"attack","flags":["initiator"],"hp":100,"max_hp":100},
           {"id":"mob-1","kind":"mob","label":"a beastly fido","x":15,"y":0,"z":250,"facing":3.1416,"radius":2,"height":5,"model_id":"npc_fido","anim_state":"melee","flags":[],"hp":50,"max_hp":50}
         ]}
        """
        session.receiveInboundForTesting(try RaidWire.decodeInbound(tickJson))
        XCTAssertEqual(session.world.meleeSerial["player-1"], 3)
        XCTAssertEqual(session.world.meleeSerial["mob-1"], 2)
    }

    func testLocalPredictorMovesContinuouslyAcrossNetworkStallWithoutStopping() {
        let world = RaidWorld.room1202Sandbox(playerName: "Sin")
        let player = world.selfPlayer!
        let predictor = RaidLocalMovePredictor()
        predictor.ingestServer(x: player.x, z: player.z, movementLocked: false, now: 0)

        let renderDt = 1.0 / 60.0
        var prevX = player.x
        // Hold forward for 0.40s while ZERO server ticks arrive (400ms network stall).
        for frame in 1...24 {
            let now = Double(frame) * renderDt
            let motion = predictor.step(
                dt: renderDt, moveX: 1, moveZ: 0, facing: 0,
                movementLocked: false, world: world, now: now
            )
            XCTAssertGreaterThan(motion.x, prevX + 0.05, "Expected continuous forward motion at frame \(frame)")
            XCTAssertTrue(motion.isMoving)
            XCTAssertEqual(motion.speed, RaidMath.walkSpeed, accuracy: 1.0)
            prevX = motion.x
        }
        // Burst of server ticks catches up ~0.8 ft behind the player.
        predictor.ingestServer(x: prevX - 0.8, z: player.z, movementLocked: false, now: 0.40)
        let afterBurst = predictor.step(
            dt: renderDt, moveX: 1, moveZ: 0, facing: 0,
            movementLocked: false, world: world, now: 0.40 + renderDt
        )
        XCTAssertGreaterThan(afterBurst.x, prevX, "Burst catchup must not lurch backward")
        XCTAssertTrue(afterBurst.isMoving)
    }

    func testLocalPredictorStopsCleanlyAndSnapsOnLockOrTeleport() {
        let world = RaidWorld.room1202Sandbox(playerName: "Sin")
        let player = world.selfPlayer!
        let predictor = RaidLocalMovePredictor()
        predictor.ingestServer(x: player.x, z: player.z, movementLocked: false, now: 0)

        let renderDt = 1.0 / 60.0
        var now = 0.0
        for frame in 1...12 {
            now = Double(frame) * renderDt
            _ = predictor.step(
                dt: renderDt, moveX: 1, moveZ: 0, facing: 0,
                movementLocked: false, world: world, now: now
            )
        }
        let stopX = predictor.x
        // Release input while server is still 0.6 ft behind and catching up: no backward rubberband.
        predictor.ingestServer(x: stopX - 0.6, z: player.z, movementLocked: false, now: now)
        let justStopped = predictor.step(
            dt: renderDt, moveX: 0, moveZ: 0, facing: 0,
            movementLocked: false, world: world, now: now + renderDt
        )
        XCTAssertFalse(justStopped.isMoving)
        XCTAssertEqual(justStopped.x, stopX, accuracy: 1e-6)

        // Teleport (>= 20 ft) and movementLocked snap immediately.
        predictor.ingestServer(x: stopX + 30, z: player.z, movementLocked: false, now: now + 0.5)
        XCTAssertEqual(predictor.x, stopX + 30, accuracy: 1e-6)

        predictor.ingestServer(x: 10, z: 250, movementLocked: true, now: now + 0.6)
        XCTAssertEqual(predictor.x, 10, accuracy: 1e-6)
    }

    func testRemoteSmootherExtrapolatesAcrossBriefJitterGapWithoutStalling() {
        let smoother = RaidEntityMotionSmoother()
        let tickInterval = 1.0 / 25.0
        smoother.ingest(id: "m1", x: 100, z: 250, facing: 0, now: 0, tickInterval: tickInterval, interpolate: true)
        smoother.ingest(id: "m1", x: 100.4, z: 250, facing: 0, now: 0.04, tickInterval: tickInterval, interpolate: true)
        let at50ms = smoother.sample(id: "m1", fallbackX: 100.4, fallbackZ: 250, animState: .walk, isFallen: false, now: 0.09, tickInterval: tickInterval, interpolate: true)
        let at70ms = smoother.sample(id: "m1", fallbackX: 100.4, fallbackZ: 250, animState: .walk, isFallen: false, now: 0.11, tickInterval: tickInterval, interpolate: true)
        XCTAssertGreaterThan(at70ms.x, at50ms.x + 0.05)
        XCTAssertTrue(at70ms.isMoving)
    }

    func testStrafeLeftAndRightProduceOppositeLateralMovementAndClipsForLocalPredictor() {
        // Mac keyboard Z/X mapping produces opposite strafe signs (-1 left, +1 right).
        var keyState = RaidMacKeyState()
        keyState.set(.strafeLeft, pressed: true)
        XCTAssertEqual(keyState.axes.strafe, -1.0, accuracy: 1e-6)
        XCTAssertEqual(RaidMacKeyState.key(for: .keyboardZ), .strafeLeft)
        XCTAssertEqual(RaidMacKeyState.key(for: .keyboardX), .strafeRight)
        keyState.set(.strafeLeft, pressed: false)
        keyState.set(.strafeRight, pressed: true)
        XCTAssertEqual(keyState.axes.strafe, 1.0, accuracy: 1e-6)

        // Facing +X (0): strafe left (-1) moves toward -Z (screen left), strafe right (+1) moves toward +Z (screen right).
        let dt = 1.0 / 60.0
        let leftVec = RaidMath.applyTankSteerAndStrafe(facing: 0, padX: 0, padY: 0, strafe: -1, dt: dt)
        let rightVec = RaidMath.applyTankSteerAndStrafe(facing: 0, padX: 0, padY: 0, strafe: 1, dt: dt)
        XCTAssertEqual(leftVec.dx, 0, accuracy: 1e-6)
        XCTAssertEqual(leftVec.dz, -1, accuracy: 1e-6)
        XCTAssertEqual(rightVec.dx, 0, accuracy: 1e-6)
        XCTAssertEqual(rightVec.dz, 1, accuracy: 1e-6)

        let world = RaidWorld.room1202Sandbox(playerName: "Sin")
        let player = world.selfPlayer!
        let predictor = RaidLocalMovePredictor()
        predictor.ingestServer(x: player.x, z: player.z, movementLocked: false, now: 0)
        let animator = RaidCharacterAnimator()
        let library = RaidCharacterLibrary(bundle: Bundle(for: RaidCharacterAnimationTests.self))

        // Hold strafe left for 6 frames: z decreases and animator selects .strafeLeft (strafe_walk_left).
        var now = 0.0
        var leftMotion = predictor.currentMotion
        for frame in 1...6 {
            now = Double(frame) * dt
            leftMotion = predictor.step(
                dt: dt, moveX: leftVec.dx, moveZ: leftVec.dz, facing: 0,
                movementLocked: false, world: world, now: now
            )
            let obs = RaidAnimationObservation(
                dt: dt, speed: leftMotion.speed, moveAngle: leftMotion.moveAngle,
                isMoving: leftMotion.isMoving, animState: .walk, isDead: false, hp: 100
            )
            animator.update(obs, library: library)
        }
        XCTAssertLessThan(leftMotion.z, player.z - 0.5, "Strafe left must move toward -Z")
        XCTAssertEqual(leftMotion.moveAngle, -.pi / 2, accuracy: 1e-6)
        XCTAssertEqual(animator.current, .strafeLeft)
        XCTAssertEqual(animator.current.rawValue, "strafe_walk_left")

        // Switch directly to strafe right without releasing: z increases and animator switches to .strafeRight (strafe_walk_right).
        let zAfterLeft = leftMotion.z
        var rightMotion = leftMotion
        for frame in 7...18 {
            now = Double(frame) * dt
            rightMotion = predictor.step(
                dt: dt, moveX: rightVec.dx, moveZ: rightVec.dz, facing: 0,
                movementLocked: false, world: world, now: now
            )
            let obs = RaidAnimationObservation(
                dt: dt, speed: rightMotion.speed, moveAngle: rightMotion.moveAngle,
                isMoving: rightMotion.isMoving, animState: .walk, isDead: false, hp: 100
            )
            animator.update(obs, library: library)
        }
        XCTAssertGreaterThan(rightMotion.z, zAfterLeft + 1.0, "Strafe right must move toward +Z")
        XCTAssertEqual(rightMotion.moveAngle, .pi / 2, accuracy: 1e-6)
        XCTAssertEqual(animator.current, .strafeRight)
        XCTAssertEqual(animator.current.rawValue, "strafe_walk_right")

        // Verify opposite lateral signs and locomotion across non-zero facing (facing +Z = pi/2: right is -X, left is +X).
        let leftAtPi2 = RaidMath.applyTankSteerAndStrafe(facing: .pi / 2, padX: 0, padY: 0, strafe: -1, dt: dt)
        let rightAtPi2 = RaidMath.applyTankSteerAndStrafe(facing: .pi / 2, padX: 0, padY: 0, strafe: 1, dt: dt)
        XCTAssertEqual(leftAtPi2.dx, 1, accuracy: 1e-6)
        XCTAssertEqual(rightAtPi2.dx, -1, accuracy: 1e-6)
        let leftAngle = RaidMath.wrapAngle(RaidMath.facing(dx: leftAtPi2.dx, dz: leftAtPi2.dz) - .pi / 2)
        let rightAngle = RaidMath.wrapAngle(RaidMath.facing(dx: rightAtPi2.dx, dz: rightAtPi2.dz) - .pi / 2)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: RaidAnimationObservation(dt: dt, speed: 15, moveAngle: leftAngle, isMoving: true, animState: .walk, isDead: false)), .strafeLeft)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: RaidAnimationObservation(dt: dt, speed: 15, moveAngle: rightAngle, isMoving: true, animState: .walk, isDead: false)), .strafeRight)
    }

    func testRemoteSmootherSelectsAndPreservesStrafeLeftVsRight() {
        let smoother = RaidEntityMotionSmoother()
        let tickInterval = 1.0 / 25.0

        // Remote entity facing 0 (+X), moving -Z (left).
        smoother.ingest(id: "p2", x: 100, z: 250, facing: 0, now: 0, tickInterval: tickInterval, interpolate: true)
        smoother.ingest(id: "p2", x: 100, z: 249.4, facing: 0, now: 0.04, tickInterval: tickInterval, interpolate: true)
        let leftSample = smoother.sample(id: "p2", fallbackX: 100, fallbackZ: 249.4, animState: .walk, isFallen: false, now: 0.06, tickInterval: tickInterval, interpolate: true)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: RaidAnimationObservation(dt: 0.016, speed: leftSample.speed, moveAngle: leftSample.moveAngle, isMoving: leftSample.isMoving, animState: .walk, isDead: false)), .strafeLeft)

        // Past hold window while animState is still .walk, strafeLeft is preserved.
        let leftAfterHold = smoother.sample(id: "p2", fallbackX: 100, fallbackZ: 249.4, animState: .walk, isFallen: false, now: 0.30, tickInterval: tickInterval, interpolate: true)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: RaidAnimationObservation(dt: 0.016, speed: leftAfterHold.speed, moveAngle: leftAfterHold.moveAngle, isMoving: leftAfterHold.isMoving, animState: .walk, isDead: false)), .strafeLeft)

        // Reverse to +Z (right).
        smoother.ingest(id: "p2", x: 100, z: 250.0, facing: 0, now: 0.34, tickInterval: tickInterval, interpolate: true)
        let rightSample = smoother.sample(id: "p2", fallbackX: 100, fallbackZ: 250.0, animState: .walk, isFallen: false, now: 0.36, tickInterval: tickInterval, interpolate: true)
        XCTAssertEqual(RaidCharacterAnimator.locomotion(for: RaidAnimationObservation(dt: 0.016, speed: rightSample.speed, moveAngle: rightSample.moveAngle, isMoving: rightSample.isMoving, animState: .walk, isDead: false)), .strafeRight)
    }

    func testLocalPredictorIgnoresDuplicateTickRedrawsAndResumesAfterKillAndCombatLock() {
        var world = RaidWorld.room1202Sandbox(playerName: "Sin")
        let player = world.selfPlayer!
        let predictor = RaidLocalMovePredictor()
        predictor.ingestServer(x: player.x, z: player.z, movementLocked: false, now: 0, tick: 1)

        // Simulate combat lock (stun) then clearing, plus a mob replaced by a corpse in world.entities.
        predictor.ingestServer(x: player.x + 2, z: player.z, movementLocked: true, now: 0.04, tick: 2)
        let locked = predictor.step(dt: 1.0 / 60.0, moveX: 1, moveZ: 0, facing: 0, movementLocked: true, world: world, now: 0.05)
        XCTAssertFalse(locked.isMoving)
        XCTAssertEqual(locked.x, player.x + 2, accuracy: 1e-6)

        // Replace living mob with a corpse (simulating killing a beastly fido) and clear movementLocked.
        world.entities.removeAll { $0.kind == .mob }
        world.entities.append(RaidEntity(
            id: "corpse-fido-1", kind: .corpse, label: "a misshapen corpse of a beastly fido",
            x: player.x + 6, y: 0, z: player.z, facing: 0, radius: 2, height: 1,
            modelId: "npc_fido", animState: .idle, flags: ["dead"]
        ))
        predictor.ingestServer(x: player.x + 2, z: player.z, movementLocked: false, now: 0.08, tick: 3)

        // Now simulate 60 Hz SwiftUI redraws re-ingesting the SAME server tick (tick: 3) for 0.45s
        // while moving forward (network stall): must NOT false-trigger serverBlocked or stutter backward.
        let dt = 1.0 / 60.0
        var prevX = predictor.x
        for frame in 1...27 {
            let now = 0.08 + Double(frame) * dt
            predictor.ingestServer(x: player.x + 2, z: player.z, movementLocked: false, now: now, tick: 3)
            let motion = predictor.step(dt: dt, moveX: 1, moveZ: 0, facing: 0, movementLocked: false, world: world, now: now)
            // Full speed until the 3 ft lead cap; after that the predictor slows but never pulls back.
            XCTAssertGreaterThan(motion.x, prevX + (frame <= 15 ? 0.05 : 0.0), "Stale tick redraws must not stall prediction at frame \(frame)")
            XCTAssertTrue(motion.isMoving)
            prevX = motion.x
        }
    }

    func testLocalPredictorDoesNotSnapBackwardOnStopWithinTolerance() {
        let world = RaidWorld.room1202Sandbox(playerName: "Sin")
        let player = world.selfPlayer!
        let predictor = RaidLocalMovePredictor()
        predictor.ingestServer(x: player.x, z: player.z, movementLocked: false, now: 0, tick: 1)

        let dt = 1.0 / 60.0
        var now = 0.0
        for frame in 1...12 {
            now = Double(frame) * dt
            _ = predictor.step(dt: dt, moveX: 1, moveZ: 0, facing: 0, movementLocked: false, world: world, now: now)
        }
        let stopX = predictor.x

        // Server settles 1.6 ft behind predicted stop point (within 2.0 ft tolerance), even with a stale lastServerMoveAt.
        predictor.ingestServer(x: stopX - 1.6, z: player.z, movementLocked: false, now: now + 0.15, tick: 2)
        for frame in 1...60 {
            let t = now + Double(frame) * dt
            let motion = predictor.step(dt: dt, moveX: 0, moveZ: 0, facing: 0, movementLocked: false, world: world, now: t)
            XCTAssertFalse(motion.isMoving)
            XCTAssertEqual(motion.x, stopX, accuracy: 1e-6, "Must not snap backward within stop tolerance at frame \(frame)")
        }

        // Server 2.8 ft behind is still within the 3 ft stop tolerance: hold the stop point.
        predictor.ingestServer(x: stopX - 2.8, z: player.z, movementLocked: false, now: now + 1.1, tick: 3)
        let held = predictor.step(dt: dt, moveX: 0, moveZ: 0, facing: 0, movementLocked: false, world: world, now: now + 1.1 + dt)
        XCTAssertEqual(held.x, stopX, accuracy: 1e-6)

        // Real divergence (9 ft behind) that persists across settled server ticks eases gently, never snaps.
        var tick = 4
        var t = now + 1.2
        predictor.ingestServer(x: stopX - 9.0, z: player.z, movementLocked: false, now: t, tick: tick)
        var firstPull: RaidSmoothedMotion?
        for i in 0..<40 {
            t += dt
            if i % 3 == 0 {
                tick += 1
                predictor.ingestServer(x: stopX - 9.0, z: player.z, movementLocked: false, now: t, tick: tick)
            }
            let m = predictor.step(dt: dt, moveX: 0, moveZ: 0, facing: 0, movementLocked: false, world: world, now: t)
            if firstPull == nil && m.x < stopX - 1e-9 { firstPull = m }
            XCTAssertGreaterThanOrEqual(m.x, stopX - 6.0 - 1e-6, "Correction stops at the tolerance edge")
        }
        XCTAssertNotNil(firstPull)
        XCTAssertGreaterThan(firstPull!.x, stopX - 0.5, "Large divergence must pull gently, not snap")
    }

    func testStopWithServerLagUpToThreeFeetNeverSlidesBackOverOneSecondOfTicks() {
        let world = RaidWorld.room1202Sandbox(playerName: "Sin")
        let player = world.selfPlayer!
        let dt = 1.0 / 60.0
        let tickDt = 1.0 / 25.0
        for lag in [1.0, 1.5, 2.0, 2.5, 3.0] {
            for strafe in [false, true] {
                let predictor = RaidLocalMovePredictor()
                predictor.ingestServer(x: player.x, z: player.z, movementLocked: false, now: 0, tick: 1)
                var now = 0.0
                var tick = 1
                var nextTick = tickDt
                let mx = strafe ? 0.0 : 1.0
                let mz = strafe ? 1.0 : 0.0
                // Walk (or strafe right) for 1 s; server ticks trail the prediction by the lag.
                while now < 1.0 {
                    now += dt
                    if now >= nextTick {
                        tick += 1
                        let sx = strafe ? player.x : predictor.x - lag
                        let sz = strafe ? predictor.z - lag : player.z
                        predictor.ingestServer(x: sx, z: sz, movementLocked: false, now: now, tick: tick)
                        nextTick += tickDt
                    }
                    _ = predictor.step(dt: dt, moveX: mx, moveZ: mz, facing: 0, movementLocked: false, world: world, now: now)
                }
                _ = predictor.step(dt: dt, moveX: 0, moveZ: 0, facing: 0, movementLocked: false, world: world, now: now + dt)
                now += dt
                let stopX = predictor.x
                let stopZ = predictor.z
                // Server settles lag ft behind the stop point and stays there for 1 s of ticks.
                let settledX = strafe ? stopX : stopX - lag
                let settledZ = strafe ? stopZ - lag : stopZ
                let end = now + 1.0
                while now < end {
                    now += dt
                    if now >= nextTick {
                        tick += 1
                        predictor.ingestServer(x: settledX, z: settledZ, movementLocked: false, now: now, tick: tick)
                        nextTick += tickDt
                    }
                    let m = predictor.step(dt: dt, moveX: 0, moveZ: 0, facing: 0, movementLocked: false, world: world, now: now)
                    XCTAssertEqual(m.x, stopX, accuracy: 1e-6, "Stop moved x (lag \(lag), strafe \(strafe))")
                    XCTAssertEqual(m.z, stopZ, accuracy: 1e-6, "Stop moved z (lag \(lag), strafe \(strafe))")
                    XCTAssertFalse(m.isMoving)
                }
            }
        }
    }

    @MainActor
    func testPredictionSpeedMatchesServerAndFallsBackToTwelve() throws {
        let session = RaidSession(playerName: "Nilgirian", logStore: RaidLogStore())
        defer { session.shutdown() }
        let cases: [(String, Double)] = [("", 12.0), ("\"walk_speed_ft_s\": 12.0,", 12.0), ("\"walk_speed_ft_s\": 18.0,", 18.0), ("\"walk_speed_ft_s\": 0,", 12.0), ("\"walk_speed_ft_s\": -3,", 12.0)]
        for (field, expected) in cases {
            let json = """
            {"type":"raid_init","raid_id":"raid-speed","room_id":1202,"self_id":"player-1","initiator_id":"player-1",
             "map":{"length":1000,"width":500,"height_cap":50},"start":{"x":100,"z":250},"tick_hz":25, FIELD
             "entities":[
               {"id":"player-1","kind":"player","label":"Nilgirian","x":100,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":[],"hp":100,"max_hp":100}
             ]}
            """.replacingOccurrences(of: "FIELD", with: field)
            session.receiveInboundForTesting(try RaidWire.decodeInbound(json))
            let world = session.world
            XCTAssertEqual(world.walkSpeed, expected, accuracy: 1e-9)
            XCTAssertEqual(world.predictionTolerance, expected * 0.25, accuracy: 1e-9)
            for (mx, mz) in [(1.0, 0.0), (-1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                let predictor = RaidLocalMovePredictor()
                predictor.ingestServer(x: 100, z: 250, movementLocked: false, now: 0, tick: 0)
                var m = predictor.currentMotion
                for tick in 1...25 {
                    // Server and client advance together at the advertised speed.
                    let now = Double(tick) * 0.04
                    m = predictor.step(dt: 0.04, moveX: mx, moveZ: mz, facing: 0, movementLocked: false, world: world, now: now)
                    predictor.ingestServer(x: 100 + mx * expected * now, z: 250 + mz * expected * now, movementLocked: false, now: now, tick: tick)
                }
                XCTAssertEqual(m.x, 100 + mx * expected, accuracy: 1e-6)
                XCTAssertEqual(m.z, 250 + mz * expected, accuracy: 1e-6)
                XCTAssertEqual(m.speed, expected, accuracy: 1e-6)
            }
            let smoother = RaidEntityMotionSmoother()
            smoother.ingest(id: "p2", x: 100, z: 250, facing: 0, now: 0, tickInterval: 0.04, interpolate: true)
            let fallback = smoother.sample(id: "p2", fallbackX: 100, fallbackZ: 250, animState: .walk, isFallen: false, now: 0.5, tickInterval: 0.04, interpolate: true, referenceSpeed: world.walkSpeed)
            XCTAssertEqual(fallback.speed, expected, accuracy: 1e-6)
        }
        XCTAssertEqual(RaidCharacterAnimator.referenceWalkSpeed, 12.0, accuracy: 1e-9)
        XCTAssertEqual(RaidWorld.room1202Sandbox(playerName: "Sin").predictionTolerance, 3.0, accuracy: 1e-9)
    }

    func testStopNeverSlidesBackWithRealisticNetworkLatency() {
        let world = RaidWorld.room1202Sandbox(playerName: "Sin")
        let player = world.selfPlayer!
        // 100 Hz frames; server ticks every 40 ms. RTT 0, 80, 160 ms.
        for oneWayFrames in [0, 4, 8] {
            for (mx, mz) in [(1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                let predictor = RaidLocalMovePredictor()
                predictor.ingestServer(x: player.x, z: player.z, movementLocked: false, now: 0, tick: 0)
                var serverDistance = 0.0
                var history: [Double] = []
                let stopFrame = 100
                var stopX = 0.0, stopZ = 0.0
                var tick = 0
                var maxLeadSeen = 0.0
                for frame in 1...260 {
                    let moving = frame <= stopFrame
                    let now = Double(frame) * 0.01
                    // Server receives input after one-way latency.
                    let serverMoving = frame - oneWayFrames > 0 && frame - oneWayFrames <= stopFrame
                    if serverMoving { serverDistance += 12.0 * 0.01 }
                    history.append(serverDistance)
                    if frame % 4 == 0 {
                        tick += 1
                        let delayed = frame - oneWayFrames > 0 ? history[frame - oneWayFrames - 1] : 0
                        predictor.ingestServer(x: player.x + mx * delayed, z: player.z + mz * delayed, movementLocked: false, now: now, tick: tick)
                    }
                    let m = predictor.step(dt: 0.01, moveX: moving ? mx : 0, moveZ: moving ? mz : 0, facing: 0, movementLocked: false, world: world, now: now)
                    if frame == stopFrame {
                        stopX = m.x
                        stopZ = m.z
                        XCTAssertEqual((stopX - player.x) * mx + (stopZ - player.z) * mz, 12.0, accuracy: 0.15)
                    } else if frame > stopFrame {
                        XCTAssertEqual(m.x, stopX, accuracy: 1e-6)
                        XCTAssertEqual(m.z, stopZ, accuracy: 1e-6)
                    }
                    maxLeadSeen = max(maxLeadSeen, (m.x - player.x) * mx + (m.z - player.z) * mz - serverDistance)
                }
                XCTAssertLessThanOrEqual(maxLeadSeen, 3.0 + 1e-6)
            }
        }
    }

    @MainActor
    func testMobWalkSpeedComesFromRaidInitAndFallsBackToTen() throws {
        let session = RaidSession(playerName: "Nilgirian", logStore: RaidLogStore())
        defer { session.shutdown() }
        let cases: [(String, Double)] = [
            ("", 10.0),
            ("\"mob_walk_speed_ft_s\": 10.0,", 10.0),
            ("\"mob_walk_speed_ft_s\": 8.0,", 8.0),
            ("\"mob_walk_speed_ft_s\": 0,", 10.0),
            ("\"mob_walk_speed_ft_s\": -2,", 10.0),
        ]
        for (field, expected) in cases {
            let json = """
            {"type":"raid_init","raid_id":"raid-mob-speed","room_id":1202,"self_id":"player-1","initiator_id":"player-1",
             "map":{"length":1000,"width":500,"height_cap":50},"start":{"x":100,"z":250},"tick_hz":25, FIELD
             "entities":[
               {"id":"player-1","kind":"player","label":"Nilgirian","x":100,"y":0,"z":250,"facing":0,"radius":2,"height":6,"model_id":"player_human","anim_state":"idle","flags":[],"hp":100,"max_hp":100}
             ]}
            """.replacingOccurrences(of: "FIELD", with: field)
            session.receiveInboundForTesting(try RaidWire.decodeInbound(json))
            XCTAssertEqual(session.world.mobWalkSpeed, expected, accuracy: 1e-9, field)
            XCTAssertEqual(session.world.walkSpeed, 12.0, accuracy: 1e-9)
        }
        XCTAssertEqual(RaidMath.mobWalkSpeed, 10.0, accuracy: 1e-9)
        // Generic NPC walk clip natural speed is 4.2 ft/s: 10 ft/s plays at about 2.38x, under the 3x cap.
        let rate = RaidGait.playbackRate(groundSpeed: 10, naturalSpeed: RaidGait.genericWalk)
        XCTAssertEqual(rate, 10.0 / 4.2, accuracy: 1e-9)
        XCTAssertLessThan(rate, RaidGait.maxRate)
        XCTAssertEqual(RaidGait.playbackRate(groundSpeed: 14, naturalSpeed: RaidGait.genericWalk), RaidGait.maxRate, accuracy: 1e-9)
    }
}
