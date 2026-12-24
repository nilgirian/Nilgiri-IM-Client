import SceneKit
import UIKit

/// Builds and updates the Phase 1 SceneKit stand-ins for Room 1202.
final class RaidSceneController: NSObject {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    var onTapEntity: ((String) -> Void)?

    private let worldRoot = SCNNode()
    private var entityNodes: [String: SCNNode] = [:]
    private let targetRing = SCNNode()
    private let aoeRing = SCNNode()
    private var mapLength = RaidMath.defaultMapLength
    private var mapWidth = RaidMath.defaultMapWidth
    private var selfId = ""

    var cameraMode: RaidCameraMode = .thirdPerson
    /// Independent of `player.facing`. `0` looks down the room toward `+x`.
    var cameraYaw: Float = 0
    var orbitPitch: Float = 0.35
    var zoom: Float = 1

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
        camera.fieldOfView = 60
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
        scene.fogStartDistance = 180
        scene.fogEndDistance = 520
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
        walls.addChildNode(wall(width: CGFloat(length) + 2, height: wallHeight, length: thickness, x: Float(length / 2), z: -0.5))
        walls.addChildNode(wall(width: CGFloat(length) + 2, height: wallHeight, length: thickness, x: Float(length / 2), z: Float(width) + 0.5))
        walls.addChildNode(wall(width: thickness, height: wallHeight, length: CGFloat(width) + 2, x: -0.5, z: Float(width / 2)))
        walls.addChildNode(wall(width: thickness, height: wallHeight, length: CGFloat(width) + 2, x: Float(length) + 0.5, z: Float(width / 2)))
        worldRoot.addChildNode(walls)
    }

    private func wall(width: CGFloat, height: CGFloat, length: CGFloat, x: Float, z: Float) -> SCNNode {
        let node = SCNNode(geometry: SCNBox(width: width, height: height, length: length, chamferRadius: 0))
        node.geometry?.firstMaterial?.diffuse.contents = UIColor(red: 0.45, green: 0.30, blue: 0.18, alpha: 1)
        node.geometry?.firstMaterial?.transparency = 1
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
        if entity.kind == .player || entity.kind == .mob {
            root.addChildNode(makeFacingWedge(radius: entity.radius))
        }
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
        if let wedge = node.childNode(withName: "facingWedge", recursively: false) {
            wedge.isHidden = entity.isDead || (entity.kind != .player && entity.kind != .mob)
        }
        if entity.kind == .player, cameraMode == .firstPerson, entity.id == selfId {
            node.childNode(withName: "body", recursively: false)?.isHidden = true
            node.childNode(withName: "label", recursively: false)?.isHidden = true
        } else {
            node.childNode(withName: "body", recursively: false)?.isHidden = false
            node.childNode(withName: "label", recursively: false)?.isHidden = false
        }
    }

    /// Flat yellow pie-slice along local `+X`, matching the ±60° facing arc.
    private func makeFacingWedge(radius: Double) -> SCNNode {
        let half = Float(RaidMath.facingHalfAngle)
        let inner = Float(max(radius * 0.2, 0.35))
        let outer = Float(radius + 2.6)
        let y: Float = 0.08
        let segments = 10
        var vertices: [SCNVector3] = [SCNVector3(inner, y, 0)]
        for index in 0...segments {
            let t = -half + (2 * half) * Float(index) / Float(segments)
            vertices.append(SCNVector3(outer * cos(t), y, outer * sin(t)))
        }
        var indices: [Int32] = []
        for index in 0..<segments {
            indices.append(contentsOf: [0, Int32(index + 1), Int32(index + 2)])
        }
        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = UIColor.systemYellow
        material.emission.contents = UIColor.systemYellow
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.transparency = 0.92
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = "facingWedge"
        return node
    }

    private func applyGeometry(body: SCNNode, entity: RaidEntity) {
        switch entity.kind {
        case .player:
            let cylinder = SCNCylinder(radius: CGFloat(entity.radius), height: CGFloat(entity.height))
            body.geometry = cylinder
            body.position = SCNVector3(0, Float(entity.height / 2), 0)
        case .mob:
            let cone = SCNCone(topRadius: 0, bottomRadius: CGFloat(entity.radius), height: CGFloat(entity.height))
            body.geometry = cone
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
        let color: UIColor
        if entity.isPetrified || entity.animState == .stone {
            color = UIColor(white: 0.55, alpha: 1)
        } else if entity.isDead {
            color = UIColor(white: 0.25, alpha: 1)
        } else {
            switch entity.kind {
            case .player:
                color = UIColor(red: 0.35, green: 0.65, blue: 0.95, alpha: 1)
            case .mob:
                color = entity.isBoss
                    ? UIColor(red: 0.55, green: 0.2, blue: 0.55, alpha: 1)
                    : UIColor(red: 0.75, green: 0.45, blue: 0.2, alpha: 1)
            case .item:
                if entity.label == "coin" {
                    color = UIColor(red: 0.9, green: 0.75, blue: 0.2, alpha: 1)
                } else if entity.label == "fountain" {
                    color = UIColor(red: 0.3, green: 0.55, blue: 0.85, alpha: 1)
                } else {
                    color = UIColor(white: 0.6, alpha: 1)
                }
            case .obstacle:
                color = UIColor(white: 0.45, alpha: 1)
            case .corpse:
                color = UIColor(red: 0.35, green: 0.22, blue: 0.18, alpha: 1)
            }
        }
        body.geometry?.firstMaterial?.diffuse.contents = color
        body.geometry?.firstMaterial?.lightingModel = .blinn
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
        let yaw = cameraYaw
        cameraNode.camera?.fieldOfView = CGFloat(cameraMode == .firstPerson ? 70 / zoom : 60)

        if cameraMode == .firstPerson {
            let eye: Float = 5.2
            cameraNode.position = SCNVector3(px, eye, pz)
            let lookDistance: Float = 20
            let pitch = RaidMath.clamp(Double(orbitPitch), min: -0.6, max: 0.6)
            let lx = px + cos(yaw) * lookDistance
            let lz = pz + sin(yaw) * lookDistance
            let ly = eye + Float(tan(pitch)) * lookDistance
            cameraNode.look(at: SCNVector3(lx, ly, lz))
            return
        }

        let distance = Float(22) / max(zoom, 0.35)
        let height = Float(12) + orbitPitch * 10
        // Sit behind the look direction so the camera stays at `P - forward * dist`.
        let cx = px - cos(yaw) * distance
        let cz = pz - sin(yaw) * distance
        cameraNode.position = SCNVector3(cx, max(3, height), cz)
        cameraNode.look(at: SCNVector3(px, 3, pz))
    }
}
