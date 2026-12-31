import Foundation
import SceneKit
import simd

/// Mixamo biped models and the shared animation-only clips bundled under `Resources/Raid/Characters`.
enum RaidCharacterModel: String, CaseIterable {
    case paladin = "male_paladin"
    case arissa = "female_arissa"
    case genericNPC = "generic_npc"
}

/// The 12 shared clips. Several actions have numbered variants that are picked at random.
enum RaidClip: String, CaseIterable {
    case idle
    case walk
    case strafeLeft = "strafe_walk_left"
    case strafeRight = "strafe_walk_right"
    case melee
    case melee02 = "melee_02"
    case hitReaction = "hit_reaction"
    case hitReaction02 = "hit_reaction_02"
    case spellCast = "spell_cast"
    case death
    case death02 = "death_02"
    case death03 = "death_03"

    static let meleeVariants: [RaidClip] = [.melee, .melee02]
    static let hitVariants: [RaidClip] = [.hitReaction, .hitReaction02]
    static let deathVariants: [RaidClip] = [.death, .death02, .death03]

    /// Locomotion loops; everything else plays once.
    var loops: Bool {
        switch self {
        case .idle, .walk, .strafeLeft, .strafeRight: return true
        default: return false
        }
    }
}

/// Local bone transform (relative to the parent bone).
struct RaidBonePose: Equatable {
    var position: SIMD3<Float>
    var rotation: simd_quatf

    static func == (lhs: RaidBonePose, rhs: RaidBonePose) -> Bool {
        lhs.position == rhs.position && lhs.rotation.vector == rhs.rotation.vector
    }
}

/// One bone track sampled from a clip's `CAKeyframeAnimation` curves.
struct RaidBoneTrack {
    /// Normalized key times in `0...1`.
    var times: [Double]
    var positions: [SIMD3<Float>]
    var rotations: [simd_quatf]

    func sample(at u: Double) -> RaidBonePose {
        let count = rotations.count
        guard count > 0 else {
            return RaidBonePose(position: positions.first ?? .zero, rotation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)))
        }
        if count == 1 || times.count != count {
            return RaidBonePose(position: positions.first ?? .zero, rotation: rotations[0])
        }
        let clamped = min(max(u, 0), 1)
        var index = 0
        while index < count - 2 && times[index + 1] < clamped {
            index += 1
        }
        let t0 = times[index]
        let t1 = times[index + 1]
        let f = t1 > t0 ? Float(min(max((clamped - t0) / (t1 - t0), 0), 1)) : 0
        let p0 = positions.count == count ? positions[index] : (positions.first ?? .zero)
        let p1 = positions.count == count ? positions[index + 1] : p0
        return RaidBonePose(
            position: simd_mix(p0, p1, SIMD3(repeating: f)),
            rotation: simd_slerp(rotations[index], rotations[index + 1], f)
        )
    }
}

/// A clip keyed by short Mixamo bone name (`mixamorig_Hips`, ...).
struct RaidClipData {
    var clip: RaidClip
    var duration: Double
    var tracks: [String: RaidBoneTrack]

    /// Pose of every animated bone at `time` seconds (clamped to the clip).
    func sample(at time: Double) -> [String: RaidBonePose] {
        let u = duration > 0 && time.isFinite ? time / duration : 0
        var out: [String: RaidBonePose] = [:]
        out.reserveCapacity(tracks.count)
        for (bone, track) in tracks {
            out[bone] = track.sample(at: u)
        }
        return out
    }
}

/// Retargets Paladin-rig clip poses onto a character's own rest pose.
///
/// Clip curves store absolute local bone transforms of the Paladin rig. Arissa's rest pose
/// differs from the Paladin's by up to ~21° on some joints (thumbs, feet), so copying the
/// absolute transforms twists her. Instead each bone gets the clip's rotation relative to the
/// Paladin rest pose, applied on top of the target's own rest rotation:
/// `target = targetRest * inverse(paladinRest) * clip`.
/// Bone translations stay at the target's rest values (keeping its proportions) except the hips,
/// whose offset from rest is scaled by the ratio of rest hip heights.
struct RaidRetargeter {
    static let hips = "mixamorig_Hips"

    var sourceRest: [String: RaidBonePose]
    var targetRest: [String: RaidBonePose]
    var hipsRatio: Float

    init(sourceRest: [String: RaidBonePose], targetRest: [String: RaidBonePose]) {
        self.sourceRest = sourceRest
        self.targetRest = targetRest
        if let s = sourceRest[Self.hips], let t = targetRest[Self.hips] {
            let sourceHeight = simd_length(s.position)
            hipsRatio = sourceHeight > 1e-4 ? simd_length(t.position) / sourceHeight : 1
        } else {
            hipsRatio = 1
        }
    }

    func retarget(_ pose: [String: RaidBonePose]) -> [String: RaidBonePose] {
        var out: [String: RaidBonePose] = [:]
        out.reserveCapacity(pose.count)
        for (bone, p) in pose {
            guard let s = sourceRest[bone], let t = targetRest[bone] else { continue }
            let rotation = simd_normalize(t.rotation * s.rotation.inverse * p.rotation)
            var position = t.position
            if bone == Self.hips {
                position = t.position + (p.position - s.position) * hipsRatio
            }
            out[bone] = RaidBonePose(position: position, rotation: rotation)
        }
        return out
    }

    /// Blend two poses (crossfade). `weight` 1 is fully `to`.
    static func blend(
        from: [String: RaidBonePose],
        to: [String: RaidBonePose],
        weight: Float
    ) -> [String: RaidBonePose] {
        let w = min(max(weight, 0), 1)
        var out = to
        for (bone, a) in from {
            guard let b = to[bone] else {
                out[bone] = a
                continue
            }
            out[bone] = RaidBonePose(
                position: simd_mix(a.position, b.position, SIMD3(repeating: w)),
                rotation: simd_slerp(a.rotation, b.rotation, w)
            )
        }
        return out
    }
}

/// Loads bundled character and clip files once, and hands out fresh character instances.
final class RaidCharacterLibrary {
    static let shared = RaidCharacterLibrary()

    private var clips: [RaidClip: RaidClipData] = [:]
    private var paladinRest: [String: RaidBonePose]?
    private var failed = false
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    static func characterURL(_ model: RaidCharacterModel, bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: model.rawValue, withExtension: "usdz", subdirectory: "Characters")
            ?? bundle.url(forResource: model.rawValue, withExtension: "usdz", subdirectory: "Resources/Raid/Characters")
            ?? bundle.url(forResource: model.rawValue, withExtension: "usdz", subdirectory: "Raid/Characters")
            ?? bundle.url(forResource: model.rawValue, withExtension: "usdz")
    }

    static func clipURL(_ clip: RaidClip, bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: clip.rawValue, withExtension: "usdz", subdirectory: "Characters/clips")
            ?? bundle.url(forResource: clip.rawValue, withExtension: "usdz", subdirectory: "Resources/Raid/Characters/clips")
            ?? bundle.url(forResource: clip.rawValue, withExtension: "usdz", subdirectory: "Raid/Characters/clips")
            ?? bundle.url(forResource: clip.rawValue, withExtension: "usdz")
    }

    /// The Paladin rest pose is the source rest for every clip (clips were authored on the Paladin rig).
    func sourceRest() -> [String: RaidBonePose]? {
        if let paladinRest { return paladinRest }
        guard let url = Self.characterURL(.paladin, bundle: bundle),
              let scene = try? SCNScene(url: url, options: nil),
              let skeleton = Self.skeletonNode(in: scene.rootNode) else { return nil }
        paladinRest = Self.restPoses(of: skeleton)
        return paladinRest
    }

    func clip(_ clip: RaidClip) -> RaidClipData? {
        if let cached = clips[clip] { return cached }
        guard let url = Self.clipURL(clip, bundle: bundle),
              let scene = try? SCNScene(url: url, options: nil),
              let skeleton = Self.skeletonNode(in: scene.rootNode),
              let key = skeleton.animationKeys.first,
              let player = skeleton.animationPlayer(forKey: key),
              let group = player.animation.value(forKey: "caAnimation") as? CAAnimationGroup else {
            return nil
        }
        var tracks: [String: RaidBoneTrack] = [:]
        for animation in group.animations ?? [] {
            guard let keyframe = animation as? CAKeyframeAnimation,
                  let path = keyframe.keyPath,
                  let values = keyframe.values else { continue }
            let parts = path.split(separator: ".")
            guard parts.count == 2 else { continue }
            let bone = String(parts[0].drop(while: { $0 == "/" }))
            let property = String(parts[1])
            var track = tracks[bone] ?? RaidBoneTrack(times: [], positions: [], rotations: [])
            let times = (keyframe.keyTimes ?? []).map { $0.doubleValue }
            switch property {
            case "position":
                track.positions = values.map(Self.vector3)
                if track.times.isEmpty { track.times = times }
            case "orientation":
                track.rotations = values.map(Self.quaternion)
                if track.times.isEmpty || times.count == track.rotations.count { track.times = times }
            default:
                break
            }
            tracks[bone] = track
        }
        guard tracks.isEmpty == false else { return nil }
        let data = RaidClipData(clip: clip, duration: player.animation.duration, tracks: tracks)
        clips[clip] = data
        return data
    }

    /// Fresh copy of a character. Each instance loads its own scene because `clone()` leaves
    /// `SCNSkinner` bones pointing at the original skeleton.
    func makeInstance(_ model: RaidCharacterModel) -> RaidCharacterInstance? {
        guard failed == false,
              let source = sourceRest(),
              let url = Self.characterURL(model, bundle: bundle),
              let scene = try? SCNScene(url: url, options: nil),
              let skeleton = Self.skeletonNode(in: scene.rootNode) else { return nil }
        var bones: [String: SCNNode] = [:]
        skeleton.enumerateHierarchy { node, _ in
            if let name = node.name, name.hasPrefix("mixamorig"), bones[name] == nil {
                bones[name] = node
            }
        }
        guard bones[RaidRetargeter.hips] != nil else { return nil }
        let rest = Self.restPoses(of: skeleton)
        let (minBound, maxBound) = scene.rootNode.boundingBox
        let height = Float(maxBound.y - minBound.y)
        guard height > 0.1 else { return nil }
        // Preload clips so a missing clip falls back to the cylinder instead of a frozen model.
        for clip in RaidClip.allCases where self.clip(clip) == nil {
            failed = true
            return nil
        }
        let container = SCNNode()
        container.name = "character:\(model.rawValue)"
        for child in scene.rootNode.childNodes {
            container.addChildNode(child)
        }
        RaidCharacterModels.brighten(container, model: model)
        return RaidCharacterInstance(
            model: model,
            root: container,
            bones: bones,
            restHeight: height,
            footOffset: Float(minBound.y),
            retargeter: RaidRetargeter(sourceRest: source, targetRest: rest)
        )
    }

    /// The skeleton node that owns the bone hierarchy (`/root/Armature/Armature`).
    static func skeletonNode(in root: SCNNode) -> SCNNode? {
        var found: SCNNode?
        root.enumerateHierarchy { node, stop in
            if node.skinner != nil, let skeleton = node.skinner?.skeleton {
                found = skeleton
                stop.pointee = true
            }
        }
        if found == nil {
            // Animation-only clip: no mesh, so find the node that carries the animation.
            root.enumerateHierarchy { node, stop in
                if node.animationKeys.isEmpty == false {
                    found = node
                    stop.pointee = true
                }
            }
        }
        return found
    }

    static func restPoses(of skeleton: SCNNode) -> [String: RaidBonePose] {
        var out: [String: RaidBonePose] = [:]
        skeleton.enumerateHierarchy { node, _ in
            guard let name = node.name, name.hasPrefix("mixamorig"), out[name] == nil else { return }
            let q = node.orientation
            out[name] = RaidBonePose(
                position: SIMD3(Float(node.position.x), Float(node.position.y), Float(node.position.z)),
                rotation: simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
            )
        }
        return out
    }

    /// SceneKit stores these keyframe values as four doubles (boxed as a CGRect), while
    /// `SCNVector3` is three floats on iOS. Read the four doubles directly.
    static func components(_ value: Any) -> (Double, Double, Double, Double)? {
        guard let boxed = value as? NSValue else { return nil }
        let type = String(cString: boxed.objCType)
        if type.contains("CGRect") {
            var rect = CGRect.zero
            boxed.getValue(&rect, size: MemoryLayout<CGRect>.size)
            return (Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height))
        }
        if MemoryLayout<SCNVector4>.size == 4 * MemoryLayout<Float>.size {
            var v = SCNVector4()
            boxed.getValue(&v, size: MemoryLayout<SCNVector4>.size)
            return (Double(v.x), Double(v.y), Double(v.z), Double(v.w))
        }
        return nil
    }

    private static func vector3(_ value: Any) -> SIMD3<Float> {
        guard let c = components(value) else { return .zero }
        return SIMD3(Float(c.0), Float(c.1), Float(c.2))
    }

    private static func quaternion(_ value: Any) -> simd_quatf {
        guard let c = components(value) else { return simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)) }
        return simd_normalize(simd_quatf(ix: Float(c.0), iy: Float(c.1), iz: Float(c.2), r: Float(c.3)))
    }
}

/// One character in the scene: node, bones, rest data, and its animation state machine.
final class RaidCharacterInstance {
    let model: RaidCharacterModel
    let root: SCNNode
    let bones: [String: SCNNode]
    /// Model height in meters at rest.
    let restHeight: Float
    let footOffset: Float
    let retargeter: RaidRetargeter
    let animator: RaidCharacterAnimator

    init(
        model: RaidCharacterModel,
        root: SCNNode,
        bones: [String: SCNNode],
        restHeight: Float,
        footOffset: Float,
        retargeter: RaidRetargeter
    ) {
        self.model = model
        self.root = root
        self.bones = bones
        self.restHeight = restHeight
        self.footOffset = footOffset
        self.retargeter = retargeter
        self.animator = RaidCharacterAnimator()
    }

    /// Writes a retargeted pose onto the bones.
    func apply(pose: [String: RaidBonePose]) {
        for (bone, p) in pose {
            guard let node = bones[bone] else { continue }
            // Skip bad samples instead of writing NaN transforms into the scene.
            let q = p.rotation
            guard q.real.isFinite, q.imag.x.isFinite, q.imag.y.isFinite, q.imag.z.isFinite else { continue }
            node.orientation = SCNVector4(q.imag.x, q.imag.y, q.imag.z, q.real)
            if bone == RaidRetargeter.hips, p.position.x.isFinite, p.position.y.isFinite, p.position.z.isFinite {
                node.position = SCNVector3(p.position.x, p.position.y, p.position.z)
            }
        }
    }
}

/// Shared sizing, model choice, death lift, and material fixes for the Mixamo characters.
enum RaidCharacterModels {
    /// One meters-to-game-units factor for every model, so their real relative heights are kept.
    static let paladinHeightMeters: Float = 1.73
    static let normalMobHeight: Double = 5
    static var unitsPerMeter: Float { Float(RaidMath.playerHeight) / paladinHeightMeters }

    /// Model-space lowest point (meters) of each generic NPC death clip's final frame.
    static let genericDeathEndY: [RaidClip: Float] = [.death: -0.440, .death02: -0.460, .death03: -0.478]

    /// Lifts the dark Mixamo diffuse textures (mean linear reflectance ~1.5-4%) while preserving
    /// directional PBR shading and normal-map contrast.
    static let diffuseBoost: CGFloat = 2.5
    /// Conservative diffuse-based ambient fill so shadows stay readable without glowing.
    static let emissionBoost: CGFloat = 0.36

    private static let logLock = NSLock()
    private static var loggedTextureModels: Set<RaidCharacterModel> = []

    struct MaterialTextureSummary {
        var totalMaterials: Int = 0
        var diffuseBound: Int = 0
        var normalBound: Int = 0
        var specularBound: Int = 0
    }

    /// Inspects whether USDZ textures (diffuse/normal/specular) reached the loaded SCNMaterials.
    static func inspectMaterialTextures(in root: SCNNode) -> MaterialTextureSummary {
        var summary = MaterialTextureSummary()
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                summary.totalMaterials += 1
                if material.diffuse.contents != nil { summary.diffuseBound += 1 }
                if material.normal.contents != nil { summary.normalBound += 1 }
                if let spec = material.specular.contents {
                    if let num = spec as? NSNumber {
                        if num.doubleValue != 0 { summary.specularBound += 1 }
                    } else {
                        summary.specularBound += 1
                    }
                }
            }
        }
        return summary
    }

    static func scale(multiplier: Float = 1) -> Float { unitsPerMeter * multiplier }

    /// Bosses keep the relative size of their primitive: boss cone 10 vs. mob cone 5.
    static func sizeMultiplier(_ entity: RaidEntity, bossVnums: Set<Int> = []) -> Float {
        if entity.kind == .mob, entity.isBoss {
            return entity.height > 0 ? max(Float(entity.height / normalMobHeight), 1) : 2
        }
        if entity.kind == .corpse, entity.isPlayerCorpse == false {
            if entity.isBoss || entity.vnum == 16004 { return 2 }
            if let vnum = entity.vnum, bossVnums.contains(vnum) { return 2 }
            return entity.height >= RaidMath.bossDefaultHeight ? 2 : 1
        }
        return 1
    }

    /// Players: `female` → Arissa; male, neutral, missing, or sandbox → Paladin.
    /// `model_id` naming a female is kept as an extra hint. Mobs, the boss, and mob corpses → generic NPC.
    static func model(for entity: RaidEntity, sandbox: Bool) -> RaidCharacterModel? {
        let playerLike = entity.kind == .player || entity.isPlayerCorpse
        if playerLike {
            if sandbox { return .paladin }
            let sex = entity.sex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if sex == "female" { return .arissa }
            if sex == nil || sex == "" {
                let id = entity.modelId.lowercased()
                if id.contains("female") || id.contains("arissa") { return .arissa }
            }
            return .paladin
        }
        switch entity.kind {
        case .mob, .corpse: return .genericNPC
        default: return nil
        }
    }

    /// Upward offset in model meters that puts the generic NPC's last death frame on the floor.
    /// Eases in over the second half of the fall; a corpse held at the end is fully raised.
    static func deathLift(model: RaidCharacterModel, clip: RaidClip, time: Double, duration: Double) -> Float {
        guard model == .genericNPC, let endY = genericDeathEndY[clip] else { return 0 }
        let full = max(-endY, 0)
        guard duration > 0, time.isFinite else { return full }
        let t = Float(min(max((time / duration - 0.5) / 0.5, 0), 1))
        return full * t * t * (3 - 2 * t)
    }

    /// Material-level fix: SceneKit binds the USDZ diffuse and normal textures, but the Paladin and
    /// generic NPC author metalness 0.5 which renders dark under physicallyBased lighting without an
    /// environment map. Treat them as non-metal, drop the aggressive gamma modifier, and apply a
    /// conservative diffuse emission fill so dark armor stays readable.
    static func brighten(_ root: SCNNode, model: RaidCharacterModel? = nil) {
        if let model {
            let shouldLog: Bool = {
                logLock.lock()
                defer { logLock.unlock() }
                return loggedTextureModels.insert(model).inserted
            }()
            if shouldLog {
                let s = inspectMaterialTextures(in: root)
                print("[RaidCharacter] \(model.rawValue): materials=\(s.totalMaterials) diffuse=\(s.diffuseBound)/\(s.totalMaterials) normal=\(s.normalBound)/\(s.totalMaterials) specular=\(s.specularBound)/\(s.totalMaterials)")
            }
        }
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                material.lightingModel = .physicallyBased
                material.metalness.contents = NSNumber(value: 0)
                if material.diffuse.contents != nil {
                    material.diffuse.intensity = diffuseBoost
                    material.emission.contents = material.diffuse.contents
                    material.emission.intensity = emissionBoost
                }
                material.shaderModifiers = nil
            }
        }
    }
}
