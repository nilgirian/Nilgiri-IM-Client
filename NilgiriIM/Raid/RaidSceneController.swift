import SceneKit
import simd
import UIKit

/// Builds and updates the Phase 1 SceneKit stand-ins for Room 1202.
final class RaidSceneController: NSObject {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    var onTapEntity: ((String) -> Void)?

    func displayedPosition(forEntityId id: String) -> SCNVector3? {
        entityNodes[id]?.position
    }

    private let worldRoot = SCNNode()
    private var entityNodes: [String: SCNNode] = [:]
    private var bodyKeys: [String: String] = [:]
    private var heightRefKeys: [String: String] = [:]
    private let targetRing = SCNNode()
    private let aoeRing = SCNNode()
    private let entranceMarker = SCNNode()
    private var mapLength = RaidMath.defaultMapLength
    private var mapWidth = RaidMath.defaultMapWidth
    private var selfId = ""
    /// Animated Mixamo bodies by entity id. Missing entries fall back to cylinders / cones.
    private var characters: [String: RaidCharacterInstance] = [:]
    /// Sandbox players are always the Paladin; live players follow `sex`.
    var playMode: RaidPlayMode = .sandbox
    /// Boss vnums seen alive, so a boss corpse keeps the boss size after the boss flag is gone.
    private var bossVnums: Set<Int> = []
    /// Displayed model height in game units, for nameplates.
    private var characterHeights: [String: Float] = [:]
    private let motionSmoother = RaidEntityMotionSmoother()
    private let localPredictor = RaidLocalMovePredictor()
    private var lastLiveFrameAt: TimeInterval?
    private var lastIngestedRaidId: String?
    private var lastIngestedTick: Int?
    struct LocalMoveInput { var dx: Double; var dz: Double; var facing: Double }
    var localMoveProvider: (() -> LocalMoveInput)?
    /// Death clip progress of the local player's model (or their corpse), from the loaded clip.
    /// Nil when the local model is missing or not playing a death clip.
    var localDeathClipProgress: RaidDeathClipProgress? {
        guard let world = latestWorld else { return nil }
        let ids = [world.selfId, "corpse-" + world.selfId]
        for id in ids {
            guard let character = characters[id] else { continue }
            let animator = character.animator
            guard animator.dead, RaidClip.deathVariants.contains(animator.current) else { continue }
            guard let duration = RaidCharacterLibrary.shared.clip(animator.current)?.duration, duration > 0 else { continue }
            return RaidDeathClipProgress(duration: duration, elapsed: animator.currentTime)
        }
        return nil
    }

    /// Current predicted local-player position in live mode, or nil before the first server tick.
    var localPredictedPosition: (x: Double, z: Double)? {
        guard playMode == .live, localPredictor.isInitialized else { return nil }
        return (localPredictor.x, localPredictor.z)
    }
    private var latestWorld: RaidWorld?
    private var lastAnimationTime: [String: TimeInterval] = [:]
    /// True once a non-empty world frame has been applied; newly appearing corpses after that play their fall animation.
    private var hasAppliedInitialWorld = false
    private var playDeathFromStartIds: Set<String> = []
    private var westWall: SCNNode?
    private var eastWall: SCNNode?
    private var southWall: SCNNode?
    private var northWall: SCNNode?
    private lazy var hexFloorTexture = makeHexFloorTexture()
    private lazy var brickWallTexture = makeBrickWallTexture()
    private lazy var entranceMarkerTexture = makeEntranceMarkerTexture()
    /// Rasterized floating-label bitmaps keyed by text plus the flash flag.
    private var labelImageCache: [String: UIImage] = [:]
    /// Black glyph bitmaps for the separate screen-space drop-shadow billboard.
    private var labelShadowCache: [String: UIImage] = [:]
    /// Viewport size in physical pixels, used to keep the nameplate shadow about 2 px.
    var viewportPixelSize = CGSize(width: 1, height: 1)
    private static let nameplateShadowPixels: Float = 2
    /// Last label appearance applied to each entity, so geometry rebuilds only on change.
    private var appliedLabelKeys: [String: String] = [:]
    /// One nameplate line: a quarter of the previous 4.4 ft height.
    private static let labelLineWorldHeight: CGFloat = 4.4 / 4
    /// Gap between the top of the body and the bottom of the label plane.
    private static let labelClearance: Float = 0.5
    /// Temporary sandbox-only toggle: draw the old cylinder/cone beside each upright character to compare heights.
    static let SHOW_SANDBOX_HEIGHT_REFERENCE = false
    private static let sandboxHeightRefGap: Float = 1.75

    var cameraMode: RaidCameraMode = .thirdPerson
    /// Offset from `player.facing`. `0` sits the camera directly behind the player.
    var orbitYaw: Float = 0
    /// 3rd-person elevation in radians. Default `π / 4` sits 25 ft above the floor.
    var orbitPitch: Float = Float(RaidMath.defaultOrbitPitch)
    var zoom: Float = Float(RaidMath.defaultZoom)

    override init() {
        super.init()
        scene.rootNode.addChildNode(worldRoot)
        configureCamera()
        configureLights()
        configureTargetRing()
        configureAoERing()
        configureEntranceMarker()
    }

    func apply(world: RaidWorld, now: TimeInterval = Date().timeIntervalSince1970) {
        latestWorld = world
        selfId = world.selfId
        let tickInterval = 1.0 / max(world.tickHz, 1.0)
        let interpolate = playMode == .live
        let raidChanged = lastIngestedRaidId != world.raidId
        if raidChanged {
            localPredictor.reset()
            lastIngestedRaidId = world.raidId
            lastIngestedTick = nil
        }
        let isNewServerTick = !interpolate || raidChanged || lastIngestedTick != world.tick
        if interpolate {
            lastIngestedTick = world.tick
        }
        if world.map.length != mapLength || world.map.width != mapWidth || worldRoot.childNode(withName: "floor", recursively: false) == nil {
            mapLength = world.map.length
            mapWidth = world.map.width
            rebuildMap(length: mapLength, width: mapWidth)
        }
        updateEntranceMarker(world: world)

        var seen = Set<String>()
        for entity in world.entities {
            seen.insert(entity.id)
            let isNew = entityNodes[entity.id] == nil
            if isNew && hasAppliedInitialWorld && entity.isFallen {
                playDeathFromStartIds.insert(entity.id)
            }
            let node = entityNodes[entity.id] ?? makeNode(for: entity)
            if isNew {
                entityNodes[entity.id] = node
                worldRoot.addChildNode(node)
            }
            refreshCharacterModel(node: node, entity: entity)
            let isLocalLive = interpolate && entity.id == world.selfId
            let motion: RaidSmoothedMotion
            var renderEntity = entity
            if isLocalLive {
                localPredictor.ingestServer(x: entity.x, z: entity.z, movementLocked: entity.movementLocked, now: now, tick: world.tick)
                motion = localPredictor.currentMotion
                if let input = localMoveProvider?() {
                    renderEntity.facing = input.facing
                }
            } else {
                if isNewServerTick || isNew {
                    motionSmoother.ingest(
                        id: entity.id,
                        x: entity.x,
                        z: entity.z,
                        facing: entity.facing,
                        now: now,
                        tickInterval: tickInterval,
                        interpolate: interpolate
                    )
                }
                motion = motionSmoother.sample(
                    id: entity.id,
                    fallbackX: entity.x,
                    fallbackZ: entity.z,
                    animState: entity.animState,
                    isFallen: entity.isFallen,
                    now: now,
                    tickInterval: tickInterval,
                    interpolate: interpolate,
                    referenceSpeed: entity.kind == .mob ? world.mobWalkSpeed : world.walkSpeed
                )
            }
            update(node: node, entity: renderEntity, motion: motion, now: now, flashing: world.isAttackFlashing(entity.id, now: now))
        }
        for (id, node) in entityNodes where seen.contains(id) == false {
            node.removeFromParentNode()
            entityNodes[id] = nil
            bodyKeys[id] = nil
            heightRefKeys[id] = nil
            appliedLabelKeys[id] = nil
            characters[id] = nil
            characterHeights[id] = nil
            motionSmoother.remove(id: id)
            lastAnimationTime[id] = nil
            playDeathFromStartIds.remove(id)
        }

        updateTargetAndAoeRings(world: world, now: now, tickInterval: tickInterval, interpolate: interpolate)
        hasAppliedInitialWorld = world.entities.isEmpty == false
        updateCamera(world: world, now: now, tickInterval: tickInterval, interpolate: interpolate)
        updateNameplateShadows()
    }

    /// Advances live-mode position interpolation and character animation at 60 Hz between 25 Hz server ticks.
    func renderLiveFrame(now: TimeInterval = Date().timeIntervalSince1970) {
        guard playMode == .live, let world = latestWorld else { return }
        let dt = lastLiveFrameAt.map { min(max(now - $0, 0), 0.1) } ?? (1.0 / 60.0)
        lastLiveFrameAt = now
        let tickInterval = 1.0 / max(world.tickHz, 1.0)
        for entity in world.entities {
            guard let node = entityNodes[entity.id] else { continue }
            var renderEntity = entity
            let motion: RaidSmoothedMotion
            if entity.id == world.selfId {
                let input = localMoveProvider?() ?? LocalMoveInput(dx: 0, dz: 0, facing: entity.facing)
                renderEntity.facing = input.facing
                motion = localPredictor.step(
                    dt: dt,
                    moveX: input.dx,
                    moveZ: input.dz,
                    facing: input.facing,
                    movementLocked: entity.movementLocked,
                    world: world,
                    now: now
                )
            } else {
                motion = motionSmoother.sample(
                    id: entity.id,
                    fallbackX: entity.x,
                    fallbackZ: entity.z,
                    animState: entity.animState,
                    isFallen: entity.isFallen,
                    now: now,
                    tickInterval: tickInterval,
                    interpolate: true,
                    referenceSpeed: entity.kind == .mob ? world.mobWalkSpeed : world.walkSpeed
                )
            }
            update(node: node, entity: renderEntity, motion: motion, now: now, flashing: world.isAttackFlashing(entity.id, now: now))
        }
        updateTargetAndAoeRings(world: world, now: now, tickInterval: tickInterval, interpolate: true)
        updateCamera(world: world, now: now, tickInterval: tickInterval, interpolate: true)
        updateNameplateShadows()
    }

    private func updateTargetAndAoeRings(world: RaidWorld, now: TimeInterval, tickInterval: TimeInterval, interpolate: Bool) {
        if let targeted = world.targetedId, let entity = world.entity(id: targeted) {
            let motion = motionSmoother.sample(
                id: entity.id,
                fallbackX: entity.x,
                fallbackZ: entity.z,
                animState: entity.animState,
                isFallen: entity.isFallen,
                now: now,
                tickInterval: tickInterval,
                interpolate: interpolate
            )
            targetRing.isHidden = false
            targetRing.position = SCNVector3(Float(motion.x), 0.08, Float(motion.z))
            let scale = Float(max(entity.radius, entity.isBox ? entity.radius : entity.radius) + 0.6)
            targetRing.scale = SCNVector3(scale, 1, scale)
        } else {
            targetRing.isHidden = true
        }

        if let visual = world.aoeVisual {
            aoeRing.isHidden = false
            aoeRing.position = SCNVector3(Float(visual.x), 0.12, Float(visual.z))
            let scale = Float(visual.radius)
            aoeRing.scale = SCNVector3(scale, 1, scale)
        } else {
            aoeRing.isHidden = true
        }
    }

    func entityId(from hit: SCNHitTestResult) -> String? {
        var node: SCNNode? = hit.node
        while let current = node {
            if current.name == "heightRef" {
                return nil
            }
            if let name = current.name, name.hasPrefix("entity:") {
                return String(name.dropFirst("entity:".count))
            }
            node = current.parent
        }
        return nil
    }

    // MARK: - Scene

    private func configureCamera() {
        let camera = SCNCamera()
        camera.zNear = 0.1
        camera.zFar = 2000
        camera.projectionDirection = .horizontal
        camera.fieldOfView = CGFloat(RaidMath.defaultThirdPersonHorizontalFOV)
        camera.wantsHDR = false
        cameraNode.camera = camera
        cameraNode.name = "camera"
        scene.rootNode.addChildNode(cameraNode)
    }

    private func configureLights() {
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 320
        ambient.light?.color = UIColor(white: 0.7, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 640
        sun.light?.castsShadow = false
        sun.eulerAngles = SCNVector3(-0.9, 0.6, 0)
        scene.rootNode.addChildNode(sun)

        scene.background.contents = UIColor(red: 0.08, green: 0.1, blue: 0.14, alpha: 1)
        // Keep the 1000×500 room readable from the ~100–250 ft tactical camera.
        scene.fogStartDistance = 900
        scene.fogEndDistance = 1900
        scene.fogColor = UIColor(red: 0.08, green: 0.1, blue: 0.14, alpha: 1)
    }

    private func configureTargetRing() {
        let torus = SCNTorus(ringRadius: 1.0, pipeRadius: 0.08)
        torus.firstMaterial?.diffuse.contents = UIColor.systemYellow
        torus.firstMaterial?.emission.contents = UIColor.systemYellow
        targetRing.geometry = torus
        targetRing.eulerAngles.x = .pi / 2
        targetRing.isHidden = true
        worldRoot.addChildNode(targetRing)
    }

    private func configureAoERing() {
        let torus = SCNTorus(ringRadius: 1.0, pipeRadius: 0.12)
        torus.firstMaterial?.diffuse.contents = UIColor.systemOrange
        torus.firstMaterial?.emission.contents = UIColor.systemOrange.withAlphaComponent(0.8)
        torus.firstMaterial?.transparency = 0.85
        aoeRing.geometry = torus
        aoeRing.eulerAngles.x = .pi / 2
        aoeRing.isHidden = true
        worldRoot.addChildNode(aoeRing)
    }

    /// Flat 20 ft white semicircle on the floor. Local `+X` is the inward arch;
    /// `updateEntranceMarker` yaws it so the flat edge stays flush with the entrance wall.
    /// Inner 5 ft is solid 50% white; the outer band fades to 10% at 20 ft.
    private func configureEntranceMarker() {
        entranceMarker.geometry = makeEntranceSemicircleGeometry()
        entranceMarker.name = "entranceMarker"
        entranceMarker.castsShadow = false
        worldRoot.addChildNode(entranceMarker)
    }

    private func updateEntranceMarker(world: RaidWorld) {
        let wall = RaidMath.entranceMarkerWall(
            startX: world.startX,
            startZ: world.startZ,
            mapLength: mapLength,
            mapWidth: mapWidth
        )
        let center = RaidMath.entranceMarkerCenter(
            startX: world.startX,
            startZ: world.startZ,
            mapLength: mapLength,
            mapWidth: mapWidth,
            radius: RaidMath.entranceOuterRadius
        )
        entranceMarker.position = SCNVector3(
            Float(center.x),
            Float(RaidMath.entranceMarkerY),
            Float(center.z)
        )
        entranceMarker.eulerAngles.y = Float(
            RaidMath.sceneKitYaw(facing: RaidMath.entranceMarkerFacing(wall: wall))
        )
    }

    /// Semicircle disk in the local XZ plane, arching toward `+X` across `[-π/2, +π/2]`.
    /// UVs map the 20 ft radius onto a square radial-gradient texture centred on `START`.
    private func makeEntranceSemicircleGeometry() -> SCNGeometry {
        let radius = Float(RaidMath.entranceOuterRadius)
        let segments = 64
        var vertices: [SCNVector3] = [SCNVector3(0, 0, 0)]
        var normals: [SCNVector3] = [SCNVector3(0, 1, 0)]
        var texcoords: [CGPoint] = [CGPoint(x: 0.5, y: 0.5)]
        var indices: [Int32] = []
        let start = Float(-Double.pi / 2)
        let end = Float(Double.pi / 2)
        for index in 0...segments {
            let t = start + (end - start) * Float(index) / Float(segments)
            let x = radius * cos(t)
            let z = radius * sin(t)
            vertices.append(SCNVector3(x, 0, z))
            normals.append(SCNVector3(0, 1, 0))
            texcoords.append(entranceMarkerUV(x: x, z: z, radius: radius))
        }
        for index in 0..<segments {
            indices.append(contentsOf: [0, Int32(index + 2), Int32(index + 1)])
        }
        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: vertices),
                SCNGeometrySource(normals: normals),
                SCNGeometrySource(textureCoordinates: texcoords)
            ],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        let material = SCNMaterial()
        material.diffuse.contents = entranceMarkerTexture
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        material.diffuse.mipFilter = .linear
        material.lightingModel = .constant
        material.blendMode = .alpha
        material.transparencyMode = .aOne
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = true
        material.isDoubleSided = true
        geometry.materials = [material]
        return geometry
    }

    /// Local XZ → UV. Texture covers `[-R, R] × [-R, R]` with `START` at the centre.
    private func entranceMarkerUV(x: Float, z: Float, radius: Float) -> CGPoint {
        let diameter = max(radius * 2, 1e-6)
        return CGPoint(
            x: CGFloat((x + radius) / diameter),
            y: CGFloat((z + radius) / diameter)
        )
    }

    /// Square radial gradient: 50% white through 5 ft, linear fade to 10% at 20 ft, clear beyond.
    private func makeEntranceMarkerTexture() -> UIImage {
        let pixelSize = 1024
        let bytesPerPixel = 4
        let bytesPerRow = pixelSize * bytesPerPixel
        var data = [UInt8](repeating: 0, count: pixelSize * bytesPerRow)
        let outer = RaidMath.entranceOuterRadius
        let diameter = outer * 2.0
        for py in 0..<pixelSize {
            for px in 0..<pixelSize {
                let localX = (Double(px) + 0.5) / Double(pixelSize) * diameter - outer
                let localZ = (Double(py) + 0.5) / Double(pixelSize) * diameter - outer
                let alpha = RaidMath.entranceMarkerAlpha(distance: hypot(localX, localZ))
                let channel = UInt8((min(max(alpha, 0), 1) * 255).rounded())
                let offset = py * bytesPerRow + px * bytesPerPixel
                data[offset] = channel
                data[offset + 1] = channel
                data[offset + 2] = channel
                data[offset + 3] = channel
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard
            let provider = CGDataProvider(data: Data(data) as CFData),
            let image = CGImage(
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        else {
            return UIImage()
        }
        return UIImage(cgImage: image)
    }

    private func rebuildMap(length: Double, width: Double) {
        hasAppliedInitialWorld = false
        playDeathFromStartIds.removeAll()
        worldRoot.childNode(withName: "floor", recursively: false)?.removeFromParentNode()
        worldRoot.childNode(withName: "walls", recursively: false)?.removeFromParentNode()
        worldRoot.childNode(withName: "grid", recursively: false)?.removeFromParentNode()
        westWall = nil
        eastWall = nil
        southWall = nil
        northWall = nil

        let floor = SCNNode(geometry: SCNPlane(width: CGFloat(length), height: CGFloat(width)))
        floor.name = "floor"
        // SCNPlane UVs: S follows plane width (`mapLength`), T follows plane height (`mapWidth`).
        // After the −π/2 X rotation those axes stay world X and world Z, so hexes stay regular.
        floor.geometry?.firstMaterial = makeFloorMaterial(mapLength: length, mapWidth: width)
        floor.eulerAngles.x = -.pi / 2
        floor.position = SCNVector3(Float(length / 2), 0, Float(width / 2))
        worldRoot.addChildNode(floor)

        let grid = SCNNode()
        grid.name = "grid"
        let gridColor = UIColor(white: 1, alpha: 0.08)
        var x = 0.0
        while x <= length {
            grid.addChildNode(line(from: SCNVector3(Float(x), 0.02, 0), to: SCNVector3(Float(x), 0.02, Float(width)), color: gridColor))
            x += 50
        }
        var z = 0.0
        while z <= width {
            grid.addChildNode(line(from: SCNVector3(0, 0.02, Float(z)), to: SCNVector3(Float(length), 0.02, Float(z)), color: gridColor))
            z += 50
        }
        worldRoot.addChildNode(grid)

        let walls = SCNNode()
        walls.name = "walls"
        let wallHeight = CGFloat(RaidMath.perimeterWallHeight)
        let thickness: CGFloat = 1
        let south = wall(
            name: "wall-south",
            width: CGFloat(length) + 2,
            height: wallHeight,
            length: thickness,
            wallLength: length,
            x: Float(length / 2),
            z: -0.5
        )
        let north = wall(
            name: "wall-north",
            width: CGFloat(length) + 2,
            height: wallHeight,
            length: thickness,
            wallLength: length,
            x: Float(length / 2),
            z: Float(width) + 0.5
        )
        let west = wall(
            name: "wall-west",
            width: thickness,
            height: wallHeight,
            length: CGFloat(width) + 2,
            wallLength: width,
            x: -0.5,
            z: Float(width / 2)
        )
        let east = wall(
            name: "wall-east",
            width: thickness,
            height: wallHeight,
            length: CGFloat(width) + 2,
            wallLength: width,
            x: Float(length) + 0.5,
            z: Float(width / 2)
        )
        southWall = south
        northWall = north
        westWall = west
        eastWall = east
        walls.addChildNode(south)
        walls.addChildNode(north)
        walls.addChildNode(west)
        walls.addChildNode(east)
        worldRoot.addChildNode(walls)
    }

    private func wall(
        name: String,
        width: CGFloat,
        height: CGFloat,
        length: CGFloat,
        wallLength: Double,
        x: Float,
        z: Float
    ) -> SCNNode {
        let box = SCNBox(width: width, height: height, length: length, chamferRadius: 0)
        // SCNBox materials: front (+Z), right (+X), back (−Z), left (−X), top, bottom.
        // Vertical faces map S horizontally along the face and T up the wall height.
        // North/South long faces are front/back (box width); East/West long faces are right/left (box length).
        let brick = makeBrickMaterial(wallLength: wallLength, wallHeight: Double(height))
        let solid = makeSolidWallMaterial()
        if width >= length {
            box.materials = [brick, solid, brick, solid, solid, solid]
        } else {
            box.materials = [solid, brick, solid, brick, solid, solid]
        }
        let node = SCNNode(geometry: box)
        node.name = name
        node.opacity = 1
        node.position = SCNVector3(x, Float(height / 2), z)
        return node
    }

    private func makeFloorMaterial(mapLength: Double, mapWidth: Double) -> SCNMaterial {
        let material = SCNMaterial()
        let repeatScale = RaidMath.hexFloorRepeat(mapLength: mapLength, mapWidth: mapWidth)
        material.diffuse.contents = hexFloorTexture
        material.diffuse.wrapS = .repeat
        material.diffuse.wrapT = .repeat
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.diffuse.contentsTransform = SCNMatrix4MakeScale(
            Float(repeatScale.s),
            Float(repeatScale.t),
            1
        )
        material.isDoubleSided = true
        return material
    }

    private func makeBrickMaterial(wallLength: Double, wallHeight: Double) -> SCNMaterial {
        let material = makeSolidWallMaterial()
        let repeatScale = RaidMath.brickWallRepeat(wallLength: wallLength, wallHeight: wallHeight)
        material.diffuse.contents = brickWallTexture
        material.diffuse.wrapS = .repeat
        material.diffuse.wrapT = .repeat
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.diffuse.contentsTransform = SCNMatrix4MakeScale(
            Float(repeatScale.s),
            Float(repeatScale.t),
            1
        )
        return material
    }

    private func makeSolidWallMaterial() -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(red: 0.45, green: 0.30, blue: 0.18, alpha: 1)
        material.transparency = 1
        material.transparencyMode = .dualLayer
        return material
    }

    /// Pointy-top hex tile: `6 ft` flat-to-flat, two staggered rows, wraps on all four edges.
    private func makeHexFloorTexture() -> UIImage {
        let tileW = RaidMath.hexFloorTileWorldW
        let tileH = RaidMath.hexFloorTileWorldH
        let pixelWidth = 256
        let pixelHeight = max(1, Int((Double(pixelWidth) * tileH / tileW).rounded()))
        let grout = UIColor(red: 0.10, green: 0.13, blue: 0.09, alpha: 1)
        let fillA = UIColor(red: 0.62, green: 0.84, blue: 0.48, alpha: 1)
        let fillB = UIColor(red: 0.72, green: 0.90, blue: 0.56, alpha: 1)
        let groutWidth = 0.28
        let radius = RaidMath.hexFloorCircumradius
        let insetRadius = max(0.2, radius - groutWidth / 3.0.squareRoot())
        let rowStep = 1.5 * radius

        return renderTile(width: pixelWidth, height: pixelHeight, fill: grout) { context in
            for row in -2...3 {
                let odd = abs(row) % 2 == 1
                let centerY = Double(row) * rowStep
                let xShift = odd ? tileW / 2 : 0
                for col in -2...3 {
                    let centerX = Double(col) * tileW + xShift
                    let fill = ((row + col) & 1) == 0 ? fillA : fillB
                    fillHex(
                        context: context,
                        centerX: centerX,
                        centerY: centerY,
                        radius: insetRadius,
                        tileW: tileW,
                        tileH: tileH,
                        imageWidth: pixelWidth,
                        imageHeight: pixelHeight,
                        color: fill
                    )
                }
            }
        }
    }

    /// Running-bond brick tile: one `4 ft` brick per course, second course shifted `2 ft`.
    private func makeBrickWallTexture() -> UIImage {
        let tileW = RaidMath.brickTileWorldW
        let tileH = RaidMath.brickTileWorldH
        let pixelWidth = 256
        let pixelHeight = 192
        let mortar = UIColor(red: 0.28, green: 0.18, blue: 0.10, alpha: 1)
        let brickA = UIColor(red: 0.62, green: 0.44, blue: 0.28, alpha: 1)
        let brickB = UIColor(red: 0.68, green: 0.48, blue: 0.31, alpha: 1)
        let mortarWidth = 0.10
        let brickW = RaidMath.brickWidth
        let brickH = RaidMath.brickHeight

        return renderTile(width: pixelWidth, height: pixelHeight, fill: mortar) { context in
            for course in -1...2 {
                let shift = abs(course) % 2 == 1 ? brickW / 2 : 0
                let y0 = Double(course) * brickH
                for col in -1...2 {
                    let x0 = Double(col) * brickW + shift
                    let fill = ((course + col) & 1) == 0 ? brickA : brickB
                    fillWorldRect(
                        context: context,
                        x: x0 + mortarWidth / 2,
                        y: y0 + mortarWidth / 2,
                        width: brickW - mortarWidth,
                        height: brickH - mortarWidth,
                        tileW: tileW,
                        tileH: tileH,
                        imageWidth: pixelWidth,
                        imageHeight: pixelHeight,
                        color: fill
                    )
                }
            }
        }
    }

    private func renderTile(
        width: Int,
        height: Int,
        fill: UIColor,
        draw: (CGContext) -> Void
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            fill.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            draw(context)
        }
    }

    private func fillHex(
        context: CGContext,
        centerX: Double,
        centerY: Double,
        radius: Double,
        tileW: Double,
        tileH: Double,
        imageWidth: Int,
        imageHeight: Int,
        color: UIColor
    ) {
        let path = CGMutablePath()
        for index in 0..<6 {
            let angle = Double.pi / 2 - Double(index) * Double.pi / 3
            let point = imagePoint(
                worldX: centerX + radius * cos(angle),
                worldY: centerY + radius * sin(angle),
                tileW: tileW,
                tileH: tileH,
                imageWidth: imageWidth,
                imageHeight: imageHeight
            )
            if index == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        context.setFillColor(color.cgColor)
        context.addPath(path)
        context.fillPath()
    }

    private func fillWorldRect(
        context: CGContext,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        tileW: Double,
        tileH: Double,
        imageWidth: Int,
        imageHeight: Int,
        color: UIColor
    ) {
        let origin = imagePoint(
            worldX: x,
            worldY: y + height,
            tileW: tileW,
            tileH: tileH,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        let opposite = imagePoint(
            worldX: x + width,
            worldY: y,
            tileW: tileW,
            tileH: tileH,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        context.setFillColor(color.cgColor)
        context.fill(
            CGRect(
                x: origin.x,
                y: origin.y,
                width: opposite.x - origin.x,
                height: opposite.y - origin.y
            )
        )
    }

    /// World Y grows up; UIKit image Y grows down. SceneKit maps image top-left to UV (0, 0).
    private func imagePoint(
        worldX: Double,
        worldY: Double,
        tileW: Double,
        tileH: Double,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGPoint {
        CGPoint(
            x: worldX / tileW * Double(imageWidth),
            y: (1 - worldY / tileH) * Double(imageHeight)
        )
    }

    private func line(from: SCNVector3, to: SCNVector3, color: UIColor) -> SCNNode {
        let vector = SCNVector3(to.x - from.x, to.y - from.y, to.z - from.z)
        let length = CGFloat(sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z))
        let cylinder = SCNCylinder(radius: 0.04, height: length)
        cylinder.firstMaterial?.diffuse.contents = color
        let node = SCNNode(geometry: cylinder)
        node.position = SCNVector3((from.x + to.x) / 2, (from.y + to.y) / 2, (from.z + to.z) / 2)
        node.look(at: to, up: scene.rootNode.worldUp, localFront: SCNVector3(0, 1, 0))
        return node
    }

    private func makeNode(for entity: RaidEntity) -> SCNNode {
        let root = SCNNode()
        root.name = "entity:\(entity.id)"
        let body = SCNNode()
        body.name = "body"
        root.addChildNode(body)
        if let model = RaidCharacterModels.model(for: entity, sandbox: playMode == .sandbox),
           let instance = RaidCharacterLibrary.shared.makeInstance(model) {
            characters[entity.id] = instance
            body.addChildNode(instance.root)
            let wedge = SCNNode(geometry: Self.makeFrontWedgeGeometry())
            wedge.name = "wedge"
            root.addChildNode(wedge)
        }
        let plate = nameplateText(for: entity)
        let label = makeLabel(plate, flashing: false)
        label.name = "label"
        root.addChildNode(label)
        let shadow = makeLabelShadow(plate)
        shadow.name = "labelShadow"
        root.addChildNode(shadow)
        appliedLabelKeys[entity.id] = labelCacheKey(text: plate, flashing: false)
        if characters[entity.id] == nil {
            applyGeometry(body: body, entity: entity)
            applyBodyPose(body: body, entity: entity)
        }
        return root
    }

    private func update(node: SCNNode, entity: RaidEntity, motion: RaidSmoothedMotion, now: TimeInterval, flashing: Bool) {
        node.position = SCNVector3(Float(motion.x), Float(entity.y), Float(motion.z))
        // Local +X must land on world `(cos(facing), 0, sin(facing))`.
        node.eulerAngles.y = Float(RaidMath.sceneKitYaw(facing: entity.facing))
        if let body = node.childNode(withName: "body", recursively: false) {
            if let character = characters[entity.id] {
                updateCharacter(character, body: body, entity: entity, motion: motion, now: now)
            } else {
                applyGeometry(body: body, entity: entity)
                applyBodyPose(body: body, entity: entity)
                tint(body: body, entity: entity)
            }
        }
        if let wedge = node.childNode(withName: "wedge", recursively: false) {
            let radius = Float(max(entity.radius, 0.5)) * 1.15
            wedge.scale = SCNVector3(radius, 1, radius)
            wedge.isHidden = entity.isFallen
        }
        if let label = node.childNode(withName: "label", recursively: false) {
            let plate = nameplateText(for: entity)
            let key = labelCacheKey(text: plate, flashing: flashing)
            if appliedLabelKeys[entity.id] != key {
                applyLabel(label, text: plate, flashing: flashing)
                if let shadow = node.childNode(withName: "labelShadow", recursively: false) {
                    applyLabelShadow(shadow, text: plate)
                }
                appliedLabelKeys[entity.id] = key
            }
            // Plane pivot is the centre, so lift by half the stacked line height plus clearance.
            let planeHeight = Float(labelPlaneHeight(for: plate))
            let labelY: Float
            if entity.isFallen {
                labelY = Float(entity.radius * 2) + Self.labelClearance + planeHeight / 2
            } else {
                let top = characterHeights[entity.id] ?? Float(entity.height)
                labelY = top + Self.labelClearance + planeHeight / 2
            }
            label.position = SCNVector3(0, labelY, 0)
            node.childNode(withName: "labelShadow", recursively: false)?.position = SCNVector3(0, labelY, 0)
        }
        let hideSelf = entity.kind == .player && cameraMode == .firstPerson && entity.id == selfId
        if hideSelf {
            node.childNode(withName: "body", recursively: false)?.isHidden = true
            node.childNode(withName: "label", recursively: false)?.isHidden = true
            node.childNode(withName: "labelShadow", recursively: false)?.isHidden = true
            node.childNode(withName: "wedge", recursively: false)?.isHidden = true
        } else {
            node.childNode(withName: "body", recursively: false)?.isHidden = false
            node.childNode(withName: "label", recursively: false)?.isHidden = false
            node.childNode(withName: "labelShadow", recursively: false)?.isHidden = false
        }
        updateHeightReference(node: node, entity: entity, hideSelf: hideSelf)
    }

    /// Sandbox-only neutral gray cylinder (player) or cone (mob) beside each upright character for height comparison.
    private func updateHeightReference(node: SCNNode, entity: RaidEntity, hideSelf: Bool) {
        let show = Self.SHOW_SANDBOX_HEIGHT_REFERENCE
            && playMode == .sandbox
            && characters[entity.id] != nil
            && entity.isFallen == false
            && (entity.kind == .player || entity.kind == .mob)
            && hideSelf == false
        guard show else {
            node.childNode(withName: "heightRef", recursively: false)?.isHidden = true
            return
        }
        let refNode: SCNNode
        if let existing = node.childNode(withName: "heightRef", recursively: false) {
            refNode = existing
        } else {
            refNode = SCNNode()
            refNode.name = "heightRef"
            node.addChildNode(refNode)
        }
        let shape = entity.kind == .player ? "cylinder" : "cone"
        let key = "\(shape):\(entity.radius):\(entity.height)"
        if heightRefKeys[entity.id] != key || refNode.geometry == nil {
            heightRefKeys[entity.id] = key
            let geometry: SCNGeometry
            if entity.kind == .player {
                geometry = SCNCylinder(radius: CGFloat(entity.radius), height: CGFloat(entity.height))
            } else {
                geometry = SCNCone(topRadius: 0, bottomRadius: CGFloat(entity.radius), height: CGFloat(entity.height))
            }
            let material = SCNMaterial()
            material.lightingModel = .physicallyBased
            material.diffuse.contents = UIColor(white: 0.55, alpha: 1)
            material.roughness.contents = NSNumber(value: 0.85)
            material.metalness.contents = NSNumber(value: 0)
            geometry.materials = [material]
            refNode.geometry = geometry
        }
        refNode.position = SCNVector3(0, Float(entity.height / 2), Float(entity.radius) + Self.sandboxHeightRefGap)
        refNode.eulerAngles = SCNVector3Zero
        refNode.isHidden = false
    }

    // MARK: - Mixamo characters

    /// Swaps the model if the wanted one changed, for example when `sex` arrives after the first frame.
    private func refreshCharacterModel(node: SCNNode, entity: RaidEntity) {
        guard let current = characters[entity.id],
              let wanted = RaidCharacterModels.model(for: entity, sandbox: playMode == .sandbox),
              wanted != current.model,
              let body = node.childNode(withName: "body", recursively: false) else { return }
        current.root.removeFromParentNode()
        characters[entity.id] = nil
        characterHeights[entity.id] = nil
        if let replacement = RaidCharacterLibrary.shared.makeInstance(wanted) {
            characters[entity.id] = replacement
            body.addChildNode(replacement.root)
        } else {
            bodyKeys[entity.id] = nil
        }
    }

    /// Which Mixamo model an entity uses, or nil for the cylinder / cone / box stand-in.
    /// Players: female → Arissa, male or unknown (including the sandbox) → Paladin.
    /// NPCs and mobs, including the boss and their corpses → generic NPC.
    /// A missing model file falls back to the primitive stand-in.
    /// Sizes the model with the shared meters-to-units factor, stands it on the floor facing local +X,
    /// and advances its animation.
    private func updateCharacter(_ character: RaidCharacterInstance, body: SCNNode, entity: RaidEntity, motion: RaidSmoothedMotion, now: TimeInterval) {
        // The node may already have been removed (death replaces a mob with a corpse).
        guard character.root.parent === body else { return }
        if body.geometry != nil {
            body.geometry = nil
        }
        bodyKeys[entity.id] = "character"
        body.eulerAngles = SCNVector3Zero
        body.position = SCNVector3Zero
        if entity.kind == .mob, entity.isBoss, let vnum = entity.vnum {
            bossVnums.insert(vnum)
        }
        let multiplier = RaidCharacterModels.sizeMultiplier(entity, bossVnums: bossVnums)
        let scale = RaidCharacterModels.scale(multiplier: multiplier)
        character.root.scale = SCNVector3(scale, scale, scale)
        // The model faces +Z; local +X is the facing direction, so yaw it by +90°.
        character.root.eulerAngles = SCNVector3(0, Float.pi / 2, 0)
        characterHeights[entity.id] = character.restHeight * scale
        placeCharacter(character, scale: scale, lift: 0)

        let dt: Double
        if let last = lastAnimationTime[entity.id] {
            dt = min(max(now - last, 0), 0.25)
        } else {
            dt = 0
        }
        lastAnimationTime[entity.id] = now

        let fallen = entity.isFallen
        let playDeathFromStart = playDeathFromStartIds.remove(entity.id) != nil
        let observation = RaidAnimationObservation(
            dt: dt,
            speed: motion.speed,
            moveAngle: motion.moveAngle,
            isMoving: motion.isMoving,
            animState: entity.animState,
            isDead: fallen,
            hp: entity.hp,
            playDeathFromStart: playDeathFromStart,
            naturalWalkSpeed: RaidGait.naturalWalkSpeed(for: character.model, sizeMultiplier: multiplier),
            naturalStrafeSpeed: RaidGait.naturalStrafeSpeed(for: character.model, sizeMultiplier: multiplier),
            meleeSerial: latestWorld?.meleeSerial[entity.id] ?? 0,
            castSerial: latestWorld?.castSerial[entity.id] ?? 0
        )
        character.animator.update(observation, library: .shared)
        if let pose = character.animator.pose(library: .shared) {
            character.apply(pose: character.retargeter.retarget(pose))
        }
        let animator = character.animator
        let clip = animator.liftClip
        let duration = RaidCharacterLibrary.shared.clip(clip)?.duration ?? 0
        let lift = RaidCharacterModels.deathLift(model: character.model, clip: clip, time: animator.liftTime, duration: duration)
        placeCharacter(character, scale: scale, lift: lift)
        applyCharacterTint(character, entity: entity)
    }

    private func placeCharacter(_ character: RaidCharacterInstance, scale: Float, lift: Float) {
        let safeLift = lift.isFinite ? lift : 0
        character.root.position = SCNVector3(0, (-character.footOffset + safeLift) * scale, 0)
    }

    /// Petrified characters turn gray; otherwise keep the model's own materials.
    private func applyCharacterTint(_ character: RaidCharacterInstance, entity: RaidEntity) {
        let stone = entity.isPetrified || entity.animState == .stone
        character.root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                material.multiply.contents = stone ? UIColor(white: 0.55, alpha: 1) : UIColor.white
            }
        }
    }

    /// Flat yellow quarter disc on the floor in front of a model, centred on local +X (`[-π/4, +π/4]`), unit radius.
    private static func makeFrontWedgeGeometry() -> SCNGeometry {
        let half = Float(RaidMath.frontQuarterHalfAngle)
        let segments = 8
        var vertices: [SCNVector3] = [SCNVector3(0, 0.04, 0)]
        for i in 0...segments {
            let a = -half + (2 * half) * Float(i) / Float(segments)
            vertices.append(SCNVector3(cos(a), 0.04, sin(a)))
        }
        var indices: [Int32] = []
        for i in 0..<segments {
            indices.append(contentsOf: [0, Int32(i + 1), Int32(i + 2)])
        }
        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = UIColor.systemYellow
        material.emission.contents = UIColor.systemYellow.withAlphaComponent(0.35)
        material.lightingModel = .constant
        material.isDoubleSided = true
        geometry.materials = [material]
        return geometry
    }

    private func applyGeometry(body: SCNNode, entity: RaidEntity) {
        let shape: String
        if entity.kind == .player || entity.isPlayerCorpse {
            shape = "cylinder"
        } else if entity.kind == .mob || entity.kind == .corpse {
            shape = "cone"
        } else {
            shape = "box"
        }
        let key = "\(shape):\(entity.radius):\(entity.height)"
        if bodyKeys[entity.id] == key, body.geometry != nil {
            return
        }
        bodyKeys[entity.id] = key
        switch shape {
        case "cylinder":
            body.geometry = makeQuarteredCylinder(radius: Float(entity.radius), height: Float(entity.height))
        case "cone":
            body.geometry = makeQuarteredCone(radius: Float(entity.radius), height: Float(entity.height))
        default:
            let box = SCNBox(
                width: CGFloat(entity.radius * 2),
                height: CGFloat(entity.height),
                length: CGFloat(entity.radius * 2),
                chamferRadius: 0.05
            )
            body.geometry = box
        }
    }

    /// Live bodies stand upright. Dead players and corpses lie on their side on the floor.
    private func applyBodyPose(body: SCNNode, entity: RaidEntity) {
        if entity.isFallen && (entity.kind == .player || entity.kind == .mob || entity.kind == .corpse) {
            body.eulerAngles = SCNVector3(0, 0, Float.pi / 2)
            body.position = SCNVector3(0, Float(entity.radius), 0)
        } else {
            body.eulerAngles = SCNVector3Zero
            body.position = SCNVector3(0, Float(entity.height / 2), 0)
        }
    }

    private func tint(body: SCNNode, entity: RaidEntity) {
        let color = bodyColor(for: entity)
        guard let geometry = body.geometry else { return }
        if geometry.materials.count >= 2 {
            geometry.materials[0].diffuse.contents = color
            geometry.materials[0].lightingModel = .blinn
            geometry.materials[1].diffuse.contents = UIColor.systemYellow
            geometry.materials[1].emission.contents = UIColor.systemYellow.withAlphaComponent(0.35)
            geometry.materials[1].lightingModel = .blinn
        } else {
            geometry.firstMaterial?.diffuse.contents = color
            geometry.firstMaterial?.lightingModel = .blinn
        }
    }

    private func bodyColor(for entity: RaidEntity) -> UIColor {
        if entity.isPetrified || entity.animState == .stone {
            return UIColor(white: 0.55, alpha: 1)
        }
        if entity.isDead {
            return UIColor(white: 0.25, alpha: 1)
        }
        switch entity.kind {
        case .player:
            return UIColor(red: 0.35, green: 0.65, blue: 0.95, alpha: 1)
        case .mob:
            return entity.isBoss
                ? UIColor(red: 0.55, green: 0.2, blue: 0.55, alpha: 1)
                : UIColor(red: 0.75, green: 0.45, blue: 0.2, alpha: 1)
        case .item:
            let keyword = entity.targetKeyword.lowercased()
            let label = entity.label.lowercased()
            if keyword == "coin" || label.contains("coin") {
                return UIColor(red: 0.9, green: 0.75, blue: 0.2, alpha: 1)
            }
            if keyword == "fountain" || label.contains("fountain") {
                return UIColor(red: 0.3, green: 0.55, blue: 0.85, alpha: 1)
            }
            return UIColor(white: 0.6, alpha: 1)
        case .obstacle:
            return UIColor(white: 0.45, alpha: 1)
        case .corpse:
            return UIColor(red: 0.35, green: 0.22, blue: 0.18, alpha: 1)
        }
    }

    /// Cylinder with a yellow front quarter centred on local `+X` (`[-π/4, +π/4]`).
    private func makeQuarteredCylinder(radius: Float, height: Float) -> SCNGeometry {
        var mesh = QuarteredMesh()
        let half = Float(RaidMath.frontQuarterHalfAngle)
        mesh.addCylinderSector(radius: radius, height: height, from: -half, to: half, front: true)
        mesh.addCylinderSector(radius: radius, height: height, from: half, to: (2 * .pi) - half, front: false)
        return mesh.makeGeometry()
    }

    /// Cone with a yellow front quarter centred on local `+X` (`[-π/4, +π/4]`).
    private func makeQuarteredCone(radius: Float, height: Float) -> SCNGeometry {
        var mesh = QuarteredMesh()
        let half = Float(RaidMath.frontQuarterHalfAngle)
        mesh.addConeSector(radius: radius, height: height, from: -half, to: half, front: true)
        mesh.addConeSector(radius: radius, height: height, from: half, to: (2 * .pi) - half, front: false)
        return mesh.makeGeometry()
    }

    private func makeLabel(_ text: String, flashing: Bool) -> SCNNode {
        let node = SCNNode()
        node.constraints = [SCNBillboardConstraint()]
        applyLabel(node, text: text, flashing: flashing)
        return node
    }

    /// NPC/mob, mob corpse, and item plates use the short description wrapped at word boundaries
    /// (at most `RaidMath.nameplateMaxLineLength` characters per line).
    /// Players stay single-line.
    private func nameplateText(for entity: RaidEntity) -> String {
        if entity.kind == .mob
            || entity.kind == .item
            || (entity.kind == .corpse && entity.isPlayerCorpse == false) {
            return RaidMath.wrapNameplate(entity.label).joined(separator: "\n")
        }
        return entity.label
    }

    private func nameplateLineCount(_ text: String) -> Int {
        max(1, text.split(separator: "\n", omittingEmptySubsequences: false).count)
    }

    private func labelPlaneHeight(for text: String) -> CGFloat {
        Self.labelLineWorldHeight * CGFloat(nameplateLineCount(text))
    }

    private func labelCacheKey(text: String, flashing: Bool) -> String {
        flashing ? "flash:\(text)" : text
    }

    /// Billboarded plane sized to the cached high-DPI label image.
    /// Multi-line NPC plates grow in world height so each line stays the same size.
    private func applyLabel(_ node: SCNNode, text: String, flashing: Bool) {
        let image = cachedLabelImage(text, flashing: flashing)
        let aspect = image.size.width / max(image.size.height, 1)
        let height = labelPlaneHeight(for: text)
        let width = height * aspect
        let plane: SCNPlane
        if let existing = node.geometry as? SCNPlane {
            plane = existing
            plane.width = width
            plane.height = height
        } else {
            plane = SCNPlane(width: width, height: height)
            node.geometry = plane
        }
        let material = plane.firstMaterial ?? SCNMaterial()
        material.diffuse.contents = image
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = true
        material.blendMode = .alpha
        material.transparencyMode = .aOne
        plane.materials = [material]
        node.renderingOrder = 10
    }

    /// Bold system text with a crisp drop shadow: white by default, light-red while the attacker flash is active.
    /// The drop shadow is a separate black billboard, offset down-right by about 2 screen pixels.
    /// Multi-line plates stay centered so wrapped NPC short descriptions sit over the cone.
    private func cachedLabelImage(_ text: String, flashing: Bool) -> UIImage {
        let key = labelCacheKey(text: text, flashing: flashing)
        if let cached = labelImageCache[key] {
            return cached
        }
        let font = UIFont.systemFont(ofSize: 72, weight: .bold)
        let fill = flashing
            ? UIColor(red: 1.0, green: 0.48, blue: 0.48, alpha: 1)
            : UIColor.white
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fill,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text.isEmpty ? " " : text, attributes: attributes)
        let unconstrained = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let textBounds = attributed.boundingRect(
            with: unconstrained,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let textSize = CGSize(width: ceil(textBounds.width), height: ceil(textBounds.height))
        let padding: CGFloat = 12
        // Keep the previous canvas, which reserved 6 pt for the baked shadow, so glyph size stays the same.
        let size = CGSize(
            width: max(1, ceil(textSize.width + padding * 2 + 6)),
            height: max(1, ceil(textSize.height + padding * 2 + 6))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { _ in
            attributed.draw(
                with: CGRect(x: padding, y: padding, width: textSize.width, height: textSize.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
        }
        labelImageCache[key] = image
        return image
    }

    private func makeLabelShadow(_ text: String) -> SCNNode {
        let node = SCNNode()
        node.constraints = [SCNBillboardConstraint()]
        node.renderingOrder = 9
        applyLabelShadow(node, text: text)
        return node
    }

    private func applyLabelShadow(_ node: SCNNode, text: String) {
        let image = cachedShadowImage(text)
        let aspect = image.size.width / max(image.size.height, 1)
        let height = labelPlaneHeight(for: text)
        let width = height * aspect
        let plane: SCNPlane
        if let existing = node.geometry as? SCNPlane {
            plane = existing
            plane.width = width
            plane.height = height
        } else {
            plane = SCNPlane(width: width, height: height)
            node.geometry = plane
        }
        let material = plane.firstMaterial ?? SCNMaterial()
        material.diffuse.contents = image
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = true
        material.blendMode = .alpha
        material.transparencyMode = .aOne
        plane.materials = [material]
        node.renderingOrder = 9
    }

    private func cachedShadowImage(_ text: String) -> UIImage {
        if let cached = labelShadowCache[text] {
            return cached
        }
        let font = UIFont.systemFont(ofSize: 72, weight: .bold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.black,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text.isEmpty ? " " : text, attributes: attributes)
        let unconstrained = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let textBounds = attributed.boundingRect(
            with: unconstrained,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let textSize = CGSize(width: ceil(textBounds.width), height: ceil(textBounds.height))
        let padding: CGFloat = 12
        let size = CGSize(
            width: max(1, ceil(textSize.width + padding * 2 + 6)),
            height: max(1, ceil(textSize.height + padding * 2 + 6))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { _ in
            attributed.draw(
                with: CGRect(x: padding, y: padding, width: textSize.width, height: textSize.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
        }
        labelShadowCache[text] = image
        return image
    }

    /// Offset each nameplate shadow down-right by about 2 physical screen pixels,
    /// independent of label scale and camera distance.
    private func updateNameplateShadows() {
        let viewportWidth = Float(viewportPixelSize.width)
        guard viewportWidth > 1, let camera = cameraNode.camera else { return }
        let fov = Float(camera.fieldOfView) * .pi / 180
        let cam = cameraNode.simdWorldPosition
        let forward = -cameraNode.simdWorldTransform.columns.2
        let right = cameraNode.simdWorldTransform.columns.0
        let up = cameraNode.simdWorldTransform.columns.1
        for (_, node) in entityNodes {
            guard let label = node.childNode(withName: "label", recursively: false),
                  let shadow = node.childNode(withName: "labelShadow", recursively: false) else { continue }
            let labelPos = label.simdWorldPosition
            let depth = simd_dot(labelPos - cam, SIMD3<Float>(forward.x, forward.y, forward.z))
            guard depth > 0.01 else { continue }
            let worldPerPixel = 2 * depth * tan(fov / 2) / viewportWidth
            let offset = Self.nameplateShadowPixels * worldPerPixel
            let world = labelPos
                + SIMD3<Float>(right.x, right.y, right.z) * offset
                - SIMD3<Float>(up.x, up.y, up.z) * offset
                + SIMD3<Float>(forward.x, forward.y, forward.z) * (offset * 0.05)
            shadow.simdWorldPosition = world
        }
    }

    private func updateCamera(world: RaidWorld, now: TimeInterval, tickInterval: TimeInterval, interpolate: Bool) {
        guard let player = world.selfPlayer else { return }
        let motion: RaidSmoothedMotion
        let playerFacing: Double
        if interpolate && localPredictor.isInitialized {
            motion = localPredictor.currentMotion
            playerFacing = localMoveProvider?().facing ?? player.facing
        } else {
            motion = motionSmoother.sample(
                id: player.id,
                fallbackX: player.x,
                fallbackZ: player.z,
                animState: player.animState,
                isFallen: player.isFallen,
                now: now,
                tickInterval: tickInterval,
                interpolate: interpolate
            )
            playerFacing = player.facing
        }
        let px = Float(motion.x)
        let pz = Float(motion.z)
        cameraNode.camera?.projectionDirection = .horizontal

        if cameraMode == .firstPerson {
            cameraNode.camera?.fieldOfView = CGFloat(RaidMath.firstPersonHorizontalFOV(zoom: Double(zoom)))
            let eyeHeight = RaidMath.firstPersonEyeHeight(modelHeight: characterHeights[player.id].map(Double.init))
            let eye = Float(eyeHeight)
            let look = RaidMath.firstPersonLookTarget(
                playerX: motion.x,
                playerZ: motion.z,
                playerFacing: playerFacing,
                orbitYaw: Double(orbitYaw),
                pitch: Double(orbitPitch),
                eyeHeight: eyeHeight
            )
            cameraNode.simdTransform = RaidMath.makeLevelCameraTransform(
                from: SIMD3<Float>(px, eye, pz),
                to: SIMD3<Float>(Float(look.x), Float(look.y), Float(look.z))
            )
            updateWallOcclusion(cameraX: Double(px), cameraZ: Double(pz), playerX: motion.x, playerZ: motion.z, firstPerson: true)
            return
        }

        cameraNode.camera?.fieldOfView = CGFloat(RaidMath.defaultThirdPersonHorizontalFOV)
        let pose = RaidMath.thirdPersonCameraPose(
            playerX: motion.x,
            playerZ: motion.z,
            playerFacing: playerFacing,
            orbitYaw: Double(orbitYaw),
            elevation: Double(orbitPitch),
            zoom: Double(zoom)
        )
        let cx = Float(pose.x)
        let cy = Float(pose.y)
        let cz = Float(pose.z)
        cameraNode.simdTransform = RaidMath.makeLevelCameraTransform(
            from: SIMD3<Float>(cx, cy, cz),
            to: SIMD3<Float>(px, Float(RaidMath.thirdPersonTargetY), pz)
        )
        updateWallOcclusion(
            cameraX: pose.x,
            cameraZ: pose.z,
            playerX: motion.x,
            playerZ: motion.z,
            firstPerson: false,
            cameraY: pose.y
        )
    }

    private func updateWallOcclusion(
        cameraX: Double,
        cameraZ: Double,
        playerX: Double,
        playerZ: Double,
        firstPerson: Bool,
        cameraY: Double? = nil
    ) {
        let walls: [(RaidPerimeterWall, SCNNode?)] = [
            (.west, westWall),
            (.east, eastWall),
            (.south, southWall),
            (.north, northWall)
        ]
        for (wall, node) in walls {
            guard let node else { continue }
            if firstPerson {
                node.opacity = 1
                continue
            }
            let occludes = RaidMath.perimeterWallOccludesPlayer(
                wall: wall,
                cameraX: cameraX,
                cameraZ: cameraZ,
                playerX: playerX,
                playerZ: playerZ,
                mapLength: mapLength,
                mapWidth: mapWidth,
                cameraY: cameraY
            )
            node.opacity = occludes ? CGFloat(RaidMath.occludingWallOpacity) : 1
        }
    }
}

/// Two-element mesh: element 0 is the 270° body, element 1 is the 90° yellow front.
private struct QuarteredMesh {
    var vertices: [SCNVector3] = []
    var normals: [SCNVector3] = []
    var bodyIndices: [Int32] = []
    var frontIndices: [Int32] = []

    mutating func addCylinderSector(radius: Float, height: Float, from start: Float, to end: Float, front: Bool) {
        let segments = max(6, Int(ceil(abs(end - start) / (.pi / 24))))
        let y0 = -height / 2
        let y1 = height / 2
        for index in 0..<segments {
            let t0 = start + (end - start) * Float(index) / Float(segments)
            let t1 = start + (end - start) * Float(index + 1) / Float(segments)
            let p00 = SCNVector3(radius * cos(t0), y0, radius * sin(t0))
            let p10 = SCNVector3(radius * cos(t1), y0, radius * sin(t1))
            let p01 = SCNVector3(radius * cos(t0), y1, radius * sin(t0))
            let p11 = SCNVector3(radius * cos(t1), y1, radius * sin(t1))
            let mid = (t0 + t1) / 2
            let outward = SCNVector3(cos(mid), 0, sin(mid))
            addTriangle(p00, p10, p11, hint: outward, front: front)
            addTriangle(p00, p11, p01, hint: outward, front: front)

            let topCenter = SCNVector3(0, y1, 0)
            let botCenter = SCNVector3(0, y0, 0)
            addTriangle(topCenter, p01, p11, hint: SCNVector3(0, 1, 0), front: front)
            addTriangle(botCenter, p00, p10, hint: SCNVector3(0, -1, 0), front: front)
        }
        addCylinderCut(radius: radius, y0: y0, y1: y1, angle: start, outwardSign: -1, front: front)
        addCylinderCut(radius: radius, y0: y0, y1: y1, angle: end, outwardSign: 1, front: front)
    }

    mutating func addConeSector(radius: Float, height: Float, from start: Float, to end: Float, front: Bool) {
        let segments = max(6, Int(ceil(abs(end - start) / (.pi / 24))))
        let y0 = -height / 2
        let y1 = height / 2
        let apex = SCNVector3(0, y1, 0)
        let baseCenter = SCNVector3(0, y0, 0)
        for index in 0..<segments {
            let t0 = start + (end - start) * Float(index) / Float(segments)
            let t1 = start + (end - start) * Float(index + 1) / Float(segments)
            let p0 = SCNVector3(radius * cos(t0), y0, radius * sin(t0))
            let p1 = SCNVector3(radius * cos(t1), y0, radius * sin(t1))
            let mid = (t0 + t1) / 2
            let outward = SCNVector3(height * cos(mid), radius, height * sin(mid))
            addTriangle(apex, p0, p1, hint: outward, front: front)
            addTriangle(baseCenter, p0, p1, hint: SCNVector3(0, -1, 0), front: front)
        }
        addConeCut(radius: radius, y0: y0, apex: apex, angle: start, outwardSign: -1, front: front)
        addConeCut(radius: radius, y0: y0, apex: apex, angle: end, outwardSign: 1, front: front)
    }

    func makeGeometry() -> SCNGeometry {
        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: vertices),
                SCNGeometrySource(normals: normals)
            ],
            elements: [
                SCNGeometryElement(indices: bodyIndices, primitiveType: .triangles),
                SCNGeometryElement(indices: frontIndices, primitiveType: .triangles)
            ]
        )
        let body = SCNMaterial()
        body.lightingModel = .blinn
        let front = SCNMaterial()
        front.diffuse.contents = UIColor.systemYellow
        front.emission.contents = UIColor.systemYellow.withAlphaComponent(0.35)
        front.lightingModel = .blinn
        geometry.materials = [body, front]
        return geometry
    }

    private mutating func addCylinderCut(
        radius: Float,
        y0: Float,
        y1: Float,
        angle: Float,
        outwardSign: Float,
        front: Bool
    ) {
        let rim0 = SCNVector3(radius * cos(angle), y0, radius * sin(angle))
        let rim1 = SCNVector3(radius * cos(angle), y1, radius * sin(angle))
        let axis0 = SCNVector3(0, y0, 0)
        let axis1 = SCNVector3(0, y1, 0)
        let hint = SCNVector3(-sin(angle) * outwardSign, 0, cos(angle) * outwardSign)
        addTriangle(axis0, rim0, rim1, hint: hint, front: front)
        addTriangle(axis0, rim1, axis1, hint: hint, front: front)
    }

    private mutating func addConeCut(
        radius: Float,
        y0: Float,
        apex: SCNVector3,
        angle: Float,
        outwardSign: Float,
        front: Bool
    ) {
        let rim = SCNVector3(radius * cos(angle), y0, radius * sin(angle))
        let baseCenter = SCNVector3(0, y0, 0)
        let hint = SCNVector3(-sin(angle) * outwardSign, 0, cos(angle) * outwardSign)
        addTriangle(apex, baseCenter, rim, hint: hint, front: front)
    }

    private mutating func addTriangle(
        _ a: SCNVector3,
        _ b: SCNVector3,
        _ c: SCNVector3,
        hint: SCNVector3,
        front: Bool
    ) {
        var b = b
        var c = c
        var normal = cross(sub(b, a), sub(c, a))
        if dot(normal, hint) < 0 {
            swap(&b, &c)
            normal = cross(sub(b, a), sub(c, a))
        }
        normal = normalize(normal)
        let base = Int32(vertices.count)
        vertices.append(contentsOf: [a, b, c])
        normals.append(contentsOf: [normal, normal, normal])
        if front {
            frontIndices.append(contentsOf: [base, base + 1, base + 2])
        } else {
            bodyIndices.append(contentsOf: [base, base + 1, base + 2])
        }
    }
}

private func sub(_ lhs: SCNVector3, _ rhs: SCNVector3) -> SCNVector3 {
    SCNVector3(lhs.x - rhs.x, lhs.y - rhs.y, lhs.z - rhs.z)
}

private func cross(_ a: SCNVector3, _ b: SCNVector3) -> SCNVector3 {
    SCNVector3(
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    )
}

private func dot(_ a: SCNVector3, _ b: SCNVector3) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z
}

private func normalize(_ v: SCNVector3) -> SCNVector3 {
    let length = sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    if length < 1e-8 {
        return SCNVector3(0, 1, 0)
    }
    return SCNVector3(v.x / length, v.y / length, v.z / length)
}
