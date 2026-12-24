import SceneKit
import simd
import UIKit

/// Builds and updates the Phase 1 SceneKit stand-ins for Room 1202.
final class RaidSceneController: NSObject {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    var onTapEntity: ((String) -> Void)?

    private let worldRoot = SCNNode()
    private var entityNodes: [String: SCNNode] = [:]
    private var bodyKeys: [String: String] = [:]
    private let targetRing = SCNNode()
    private let aoeRing = SCNNode()
    private var mapLength = RaidMath.defaultMapLength
    private var mapWidth = RaidMath.defaultMapWidth
    private var selfId = ""
    private var westWall: SCNNode?
    private var eastWall: SCNNode?
    private var southWall: SCNNode?
    private var northWall: SCNNode?

    var cameraMode: RaidCameraMode = .thirdPerson
    /// Offset from `player.facing`. `0` sits the camera directly behind the player.
    var orbitYaw: Float = 0
    /// 3rd-person elevation in radians. Default `1.12` sits ~200 ft above the floor.
    var orbitPitch: Float = Float(RaidMath.defaultOrbitPitch)
    var zoom: Float = Float(RaidMath.defaultZoom)

    override init() {
        super.init()
        scene.rootNode.addChildNode(worldRoot)
        configureCamera()
        configureLights()
        configureTargetRing()
        configureAoERing()
    }

    func apply(world: RaidWorld) {
        selfId = world.selfId
        if world.map.length != mapLength || world.map.width != mapWidth || worldRoot.childNode(withName: "floor", recursively: false) == nil {
            mapLength = world.map.length
            mapWidth = world.map.width
            rebuildMap(length: mapLength, width: mapWidth, heightCap: world.map.heightCap)
        }

        var seen = Set<String>()
        for entity in world.entities {
            seen.insert(entity.id)
            let node = entityNodes[entity.id] ?? makeNode(for: entity)
            if entityNodes[entity.id] == nil {
                entityNodes[entity.id] = node
                worldRoot.addChildNode(node)
            }
            update(node: node, entity: entity)
        }
        for (id, node) in entityNodes where seen.contains(id) == false {
            node.removeFromParentNode()
            entityNodes[id] = nil
            bodyKeys[id] = nil
        }

        if let targeted = world.targetedId, let entity = world.entity(id: targeted) {
            targetRing.isHidden = false
            targetRing.position = SCNVector3(Float(entity.x), 0.08, Float(entity.z))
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

        updateCamera(world: world)
    }

    func entityId(from hit: SCNHitTestResult) -> String? {
        var node: SCNNode? = hit.node
        while let current = node {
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
        ambient.light?.intensity = 400
        ambient.light?.color = UIColor(white: 0.7, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 800
        sun.light?.castsShadow = false
        sun.eulerAngles = SCNVector3(-0.9, 0.6, 0)
        scene.rootNode.addChildNode(sun)

        scene.background.contents = UIColor(red: 0.08, green: 0.1, blue: 0.14, alpha: 1)
        // Keep the 1000×500 room readable from the ~200–450 ft tactical camera.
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

    private func rebuildMap(length: Double, width: Double, heightCap: Double) {
        worldRoot.childNode(withName: "floor", recursively: false)?.removeFromParentNode()
        worldRoot.childNode(withName: "walls", recursively: false)?.removeFromParentNode()
        worldRoot.childNode(withName: "grid", recursively: false)?.removeFromParentNode()
        westWall = nil
        eastWall = nil
        southWall = nil
        northWall = nil

        let floor = SCNNode(geometry: SCNPlane(width: CGFloat(length), height: CGFloat(width)))
        floor.name = "floor"
        floor.geometry?.firstMaterial?.diffuse.contents = UIColor(red: 0.18, green: 0.22, blue: 0.16, alpha: 1)
        floor.geometry?.firstMaterial?.isDoubleSided = true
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
        let wallHeight = CGFloat(heightCap)
        let thickness: CGFloat = 1
        let south = wall(
            name: "wall-south",
            width: CGFloat(length) + 2,
            height: wallHeight,
            length: thickness,
            x: Float(length / 2),
            z: -0.5
        )
        let north = wall(
            name: "wall-north",
            width: CGFloat(length) + 2,
            height: wallHeight,
            length: thickness,
            x: Float(length / 2),
            z: Float(width) + 0.5
        )
        let west = wall(
            name: "wall-west",
            width: thickness,
            height: wallHeight,
            length: CGFloat(width) + 2,
            x: -0.5,
            z: Float(width / 2)
        )
        let east = wall(
            name: "wall-east",
            width: thickness,
            height: wallHeight,
            length: CGFloat(width) + 2,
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

    private func wall(name: String, width: CGFloat, height: CGFloat, length: CGFloat, x: Float, z: Float) -> SCNNode {
        let node = SCNNode(geometry: SCNBox(width: width, height: height, length: length, chamferRadius: 0))
        node.name = name
        node.geometry?.firstMaterial?.diffuse.contents = UIColor(red: 0.45, green: 0.30, blue: 0.18, alpha: 1)
        node.geometry?.firstMaterial?.transparency = 1
        node.geometry?.firstMaterial?.transparencyMode = .dualLayer
        node.opacity = 1
        node.position = SCNVector3(x, Float(height / 2), z)
        return node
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
        let label = makeLabel(entity.label)
        label.name = "label"
        root.addChildNode(label)
        applyGeometry(body: body, entity: entity)
        return root
    }

    private func update(node: SCNNode, entity: RaidEntity) {
        node.position = SCNVector3(Float(entity.x), Float(entity.y), Float(entity.z))
        // Local +X must land on world `(cos(facing), 0, sin(facing))`.
        node.eulerAngles.y = Float(RaidMath.sceneKitYaw(facing: entity.facing))
        if let body = node.childNode(withName: "body", recursively: false) {
            applyGeometry(body: body, entity: entity)
            tint(body: body, entity: entity)
        }
        if let label = node.childNode(withName: "label", recursively: false) {
            label.position = SCNVector3(0, Float(entity.height) + 1.4, 0)
            if let text = label.geometry as? SCNText, (text.string as? String) != entity.label {
                text.string = entity.label
            }
        }
        if entity.kind == .player, cameraMode == .firstPerson, entity.id == selfId {
            node.childNode(withName: "body", recursively: false)?.isHidden = true
            node.childNode(withName: "label", recursively: false)?.isHidden = true
        } else {
            node.childNode(withName: "body", recursively: false)?.isHidden = false
            node.childNode(withName: "label", recursively: false)?.isHidden = false
        }
    }

    private func applyGeometry(body: SCNNode, entity: RaidEntity) {
        let key = "\(entity.kind.rawValue):\(entity.radius):\(entity.height)"
        if bodyKeys[entity.id] == key, body.geometry != nil {
            body.position = SCNVector3(0, Float(entity.height / 2), 0)
            return
        }
        bodyKeys[entity.id] = key
        switch entity.kind {
        case .player:
            body.geometry = makeQuarteredCylinder(radius: Float(entity.radius), height: Float(entity.height))
            body.position = SCNVector3(0, Float(entity.height / 2), 0)
        case .mob:
            body.geometry = makeQuarteredCone(radius: Float(entity.radius), height: Float(entity.height))
            body.position = SCNVector3(0, Float(entity.height / 2), 0)
        case .item, .obstacle, .corpse:
            let box = SCNBox(
                width: CGFloat(entity.radius * 2),
                height: CGFloat(entity.height),
                length: CGFloat(entity.radius * 2),
                chamferRadius: 0.05
            )
            body.geometry = box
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
            if entity.label == "coin" {
                return UIColor(red: 0.9, green: 0.75, blue: 0.2, alpha: 1)
            }
            if entity.label == "fountain" {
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

    private func makeLabel(_ text: String) -> SCNNode {
        let geometry = SCNText(string: text, extrusionDepth: 0.15)
        geometry.font = UIFont.systemFont(ofSize: 6, weight: .semibold)
        geometry.flatness = 0.2
        geometry.firstMaterial?.diffuse.contents = UIColor.white
        geometry.firstMaterial?.lightingModel = .constant
        let node = SCNNode(geometry: geometry)
        let (minBound, maxBound) = node.boundingBox
        node.pivot = SCNMatrix4MakeTranslation((minBound.x + maxBound.x) / 2, minBound.y, 0)
        node.scale = SCNVector3(0.35, 0.35, 0.35)
        node.constraints = [SCNBillboardConstraint()]
        return node
    }

    private func updateCamera(world: RaidWorld) {
        guard let player = world.selfPlayer else { return }
        let px = Float(player.x)
        let pz = Float(player.z)
        let lookYaw = Float(RaidMath.lockedCameraLookYaw(playerFacing: player.facing, orbitYaw: Double(orbitYaw)))
        cameraNode.camera?.projectionDirection = .horizontal

        if cameraMode == .firstPerson {
            cameraNode.camera?.fieldOfView = CGFloat(RaidMath.firstPersonHorizontalFOV(zoom: Double(zoom)))
            let eye: Float = 5.2
            let lookDistance: Float = 20
            let pitch = Float(RaidMath.clampOrbitPitch(Double(orbitPitch), firstPerson: true))
            let lx = px + cos(lookYaw) * lookDistance
            let lz = pz + sin(lookYaw) * lookDistance
            let ly = eye + tan(pitch) * lookDistance
            cameraNode.simdTransform = RaidMath.makeLevelCameraTransform(
                from: SIMD3<Float>(px, eye, pz),
                to: SIMD3<Float>(lx, ly, lz)
            )
            updateWallOcclusion(cameraX: Double(px), cameraZ: Double(pz), playerX: player.x, playerZ: player.z, firstPerson: true)
            return
        }

        cameraNode.camera?.fieldOfView = CGFloat(RaidMath.defaultThirdPersonHorizontalFOV)
        let pose = RaidMath.thirdPersonCameraPose(
            playerX: player.x,
            playerZ: player.z,
            playerFacing: player.facing,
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
            playerX: player.x,
            playerZ: player.z,
            firstPerson: false
        )
    }

    private func updateWallOcclusion(
        cameraX: Double,
        cameraZ: Double,
        playerX: Double,
        playerZ: Double,
        firstPerson: Bool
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
                mapWidth: mapWidth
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
