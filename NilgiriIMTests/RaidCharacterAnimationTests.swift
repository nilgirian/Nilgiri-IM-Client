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
        XCTAssertEqual(RaidSceneController.characterModel(for: entity(kind: .player, modelId: "player_human")), .paladin)
        XCTAssertEqual(RaidSceneController.characterModel(for: entity(kind: .player, modelId: "player_female")), .arissa)
        XCTAssertEqual(RaidSceneController.characterModel(for: entity(kind: .mob, modelId: "npc_fido")), .genericNPC)
        XCTAssertEqual(RaidSceneController.characterModel(for: entity(kind: .mob, modelId: "boss_spider", flags: [RaidFlag.boss])), .genericNPC)
        XCTAssertEqual(RaidSceneController.characterModel(for: entity(kind: .corpse, modelId: "npc_fido")), .genericNPC)
        XCTAssertNil(RaidSceneController.characterModel(for: entity(kind: .item, modelId: "item_coin")))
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
}
