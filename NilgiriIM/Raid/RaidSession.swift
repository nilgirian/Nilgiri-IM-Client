import Combine
import Foundation
import UIKit

enum RaidPlayMode: String {
    case sandbox
    case live
}

enum RaidCameraMode: String {
    case thirdPerson
    case firstPerson
}

/// Shared raid session for the landscape viewport. Sandbox runs locally;
/// live mode speaks `PROTOCOL.md` over WebSocket.
@MainActor
final class RaidSession: ObservableObject {
    @Published var world: RaidWorld
    @Published var logLines: [String] = []
    @Published var mode: RaidPlayMode = .sandbox
    @Published var cameraMode: RaidCameraMode = .thirdPerson
    /// Independent look yaw. Starts at `0` (down the room toward `+x`).
    @Published var cameraYaw: Double = 0
    @Published var status: String = "Sandbox"
    @Published var liveHost: String = "127.0.0.1"
    @Published var liveToken: String = ""
    @Published var showKeyboard = false
    @Published var commandText = ""
    @Published var ended = false

    let playerName: String
    private var sandbox: RaidSandboxEngine?
    private var socket: RaidWebSocketClient?
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var moveX = 0.0
    private var moveZ = 0.0
    private var padX = 0.0
    private var padY = 0.0
    private var lastSentMove = (dx: 0.0, dz: 0.0)
    var onDismiss: (() -> Void)?

    init(playerName: String) {
        self.playerName = playerName
        self.world = .room1202Sandbox(playerName: playerName)
        startSandbox()
    }

    deinit {
        displayLink?.invalidate()
    }

    func startSandbox() {
        stopLive()
        mode = .sandbox
        ended = false
        status = "Sandbox · Room 1202"
        let engine = RaidSandboxEngine(playerName: playerName)
        engine.onLeave = { [weak self] in
            Task { @MainActor in
                self?.ended = true
                self?.appendLog("You leave the raid.")
                self?.onDismiss?()
            }
        }
        sandbox = engine
        world = engine.world
        logLines = Array(engine.log.suffix(3))
        cameraYaw = 0
        padX = 0
        padY = 0
        setMove(dx: 0, dz: 0)
        startLoop()
    }

    func connectLive() {
        guard let url = RaidWire.websocketURL(host: liveHost) else {
            appendLog("Enter a raid host.")
            return
        }
        let token = liveToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.isEmpty == false else {
            appendLog("Enter a join token.")
            return
        }
        sandbox = nil
        mode = .live
        ended = false
        status = "Connecting…"
        let client = RaidWebSocketClient()
        client.onStatus = { [weak self] line in
            Task { @MainActor in
                self?.status = line
                self?.appendLog(line)
            }
        }
        client.onClosed = { [weak self] reason in
            Task { @MainActor in
                self?.status = "Disconnected"
                self?.appendLog(reason)
            }
        }
        client.onInbound = { [weak self] inbound in
            Task { @MainActor in
                self?.handle(inbound)
            }
        }
        socket = client
        cameraYaw = 0
        padX = 0
        padY = 0
        setMove(dx: 0, dz: 0)
        client.connect(url: url, token: token)
        startLoop()
    }

    func stopLive() {
        socket?.disconnect(reason: nil)
        socket = nil
    }

    func shutdown() {
        displayLink?.invalidate()
        displayLink = nil
        stopLive()
        sandbox = nil
    }

    /// D-pad axes: `padX > 0` is Right, `padY > 0` is Up. Converted with the current camera yaw.
    func setPadMove(padX: Double, padY: Double) {
        self.padX = padX
        self.padY = padY
        applyCameraRelativeMove()
    }

    func adjustCameraYaw(by delta: Double) {
        cameraYaw = RaidMath.wrapAngle(cameraYaw + delta)
        applyCameraRelativeMove()
    }

    func setMove(dx: Double, dz: Double) {
        let normalized = RaidMath.normalizeMove(dx: dx, dz: dz)
        moveX = normalized.dx
        moveZ = normalized.dz
        sandbox?.setMove(dx: moveX, dz: moveZ)
        if mode == .live {
            sendLiveMoveIfNeeded()
        }
    }

    private func applyCameraRelativeMove() {
        let worldMove = RaidMath.cameraRelativeMove(padX: padX, padY: padY, cameraYaw: cameraYaw)
        setMove(dx: worldMove.dx, dz: worldMove.dz)
    }

    func tapEntity(_ id: String) {
        if mode == .sandbox {
            sandbox?.tap(entityId: id)
            pullSandbox()
            return
        }
        guard let entity = world.entity(id: id) else { return }
        switch entity.kind {
        case .mob:
            world.targetedId = id
            socket?.sendTarget(id)
        case .corpse:
            socket?.sendAction(kind: "loot", targetId: id)
        case .item:
            if entity.isGettable {
                socket?.sendAction(kind: "pickup", targetId: id)
            } else if entity.isInteractive {
                socket?.sendAction(kind: "use", targetId: id, verb: "drink")
            }
        case .player, .obstacle:
            world.targetedId = id
            socket?.sendTarget(id)
        }
    }

    func hotButton(_ name: String) {
        if mode == .sandbox {
            sandbox?.hotButton(name)
            pullSandbox()
            if sandbox?.isEnded == true {
                ended = true
            }
            return
        }
        switch name.lowercased() {
        case "attack":
            socket?.sendAction(kind: "attack", targetId: world.targetedId)
        case "kick":
            socket?.sendAction(kind: "cast", targetId: world.targetedId, spell: "kick", aoe: false)
        case "heal":
            socket?.sendAction(kind: "cast", targetId: liveSupportTargetId(), spell: "heal", aoe: false)
        case "bless":
            socket?.sendAction(kind: "cast", targetId: liveSupportTargetId(), spell: "bless", aoe: false)
        case "fireball":
            socket?.sendAction(kind: "cast", targetId: world.targetedId, spell: "fireball", aoe: true)
            if let player = world.selfPlayer {
                world.aoeVisual = RaidAoEVisual(
                    sourceId: player.id,
                    x: player.x,
                    z: player.z,
                    radius: RaidMath.aoeRadius,
                    remaining: 1.2
                )
            }
        case "loot", "use", "loot/use":
            sendLiveContextUse()
        case "leave":
            socket?.sendAction(kind: "leave")
        default:
            break
        }
    }

    func submitCommand() {
        let text = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        commandText = ""
        command(text)
    }

    /// Hot buttons, the action menu, and the typed line all land here.
    func command(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty == false else { return }
        if mode == .sandbox {
            sandbox?.command(text)
            pullSandbox()
            if sandbox?.isEnded == true {
                ended = true
                onDismiss?()
            }
            return
        }
        socket?.sendAction(kind: "command", text: text)
    }

    func toggleCamera() {
        cameraMode = cameraMode == .thirdPerson ? .firstPerson : .thirdPerson
    }

    func dismiss() {
        shutdown()
        onDismiss?()
    }

    // MARK: - Live inbound

    private func handle(_ inbound: RaidInbound) {
        switch inbound {
        case .raidInit(let message):
            world = RaidWorld(
                raidId: message.raidId,
                roomId: message.roomId,
                selfId: message.selfId,
                initiatorId: message.initiatorId,
                map: RaidMapInfo(
                    length: message.map.length,
                    width: message.map.width,
                    heightCap: message.map.heightCap,
                    mapId: message.map.mapId
                ),
                startX: message.start.x,
                startZ: message.start.z,
                tickHz: message.tickHz,
                tick: 0,
                entities: message.entities.map { $0.asEntity() },
                targetedId: nil,
                aoeVisual: nil
            )
            status = "Live · room \(message.roomId)"
            appendLog("Raid started.")
        case .stateTick(let message):
            world.tick = message.tick
            mergeTick(message.entities.map { $0.asEntity() })
        case .event(let message):
            handleEvent(message)
        case .text(let message):
            for line in message.lines {
                appendLog(line)
            }
        case .raidEnd(let message):
            ended = true
            status = "Raid ended"
            appendLog("Raid ended (\(message.reason)).")
            stopLive()
        case .pong:
            break
        }
    }

    private func mergeTick(_ incoming: [RaidEntity]) {
        var next = world.entities
        let ids = Set(incoming.map(\.id))
        next.removeAll { ids.contains($0.id) == false }
        for entity in incoming {
            if let index = next.firstIndex(where: { $0.id == entity.id }) {
                next[index] = entity
            } else {
                next.append(entity)
            }
        }
        world.entities = next
        if let targeted = world.targetedId, world.entity(id: targeted) == nil {
            world.targetedId = nil
        }
    }

    private func handleEvent(_ event: RaidEventMessage) {
        switch event.kind {
        case "spell_aoe":
            if let sourceId = event.sourceId, let source = world.entity(id: sourceId) {
                world.aoeVisual = RaidAoEVisual(
                    sourceId: sourceId,
                    x: source.x,
                    z: source.z,
                    radius: event.radius ?? RaidMath.aoeRadius,
                    remaining: 1.2
                )
            }
            appendLog("\(event.spell ?? "spell") detonates.")
        case "action_rejected":
            appendLog(event.message ?? event.code ?? "Action rejected.")
        case "death":
            appendLog("Someone dies.")
        case "petrify":
            appendLog("A player turns to stone.")
        case "reconnect":
            appendLog("A player reconnects.")
        case "boss_down":
            appendLog("The boss is down.")
        case "loot":
            appendLog("Loot taken.")
        case "pickup":
            appendLog("Item picked up.")
        case "use":
            appendLog("Used.")
        default:
            if let message = event.message {
                appendLog(message)
            }
        }
    }

    private func sendLiveMoveIfNeeded() {
        let facing: Double? = hypot(moveX, moveZ) > 0.05 ? RaidMath.facing(dx: moveX, dz: moveZ) : world.selfPlayer?.facing
        if abs(moveX - lastSentMove.dx) > 0.01 || abs(moveZ - lastSentMove.dz) > 0.01 {
            socket?.sendMove(dx: moveX, dz: moveZ, facing: facing)
            lastSentMove = (moveX, moveZ)
        } else if hypot(moveX, moveZ) > 0.05 {
            socket?.sendMove(dx: moveX, dz: moveZ, facing: facing)
        }
    }

    private func liveSupportTargetId() -> String {
        if let id = world.targetedId,
           let entity = world.entity(id: id),
           entity.kind == .player {
            return id
        }
        return world.selfId
    }

    private func sendLiveContextUse() {
        guard let player = world.selfPlayer else { return }
        if let corpse = world.entities.first(where: { $0.kind == .corpse }) {
            socket?.sendAction(kind: "loot", targetId: corpse.id)
            return
        }
        if let item = world.entities.first(where: {
            $0.kind == .item && ($0.isGettable || $0.isInteractive)
                && RaidMath.circleInMeleeReachOfBox(
                    px: player.x, pz: player.z, playerRadius: player.radius,
                    boxX: $0.x, boxZ: $0.z, halfExtent: $0.radius
                )
        }) {
            if item.isGettable {
                socket?.sendAction(kind: "pickup", targetId: item.id)
            } else {
                socket?.sendAction(kind: "use", targetId: item.id, verb: "drink")
            }
            return
        }
        appendLog("Nothing to loot or use within 3 ft.")
    }

    // MARK: - Loop

    private func startLoop() {
        displayLink?.invalidate()
        lastTick = 0
        let link = CADisplayLink(target: LoopProxy(owner: self), selector: #selector(LoopProxy.step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    fileprivate func step(_ link: CADisplayLink) {
        if lastTick == 0 {
            lastTick = link.timestamp
            return
        }
        let dt = min(0.1, link.timestamp - lastTick)
        lastTick = link.timestamp
        if mode == .sandbox, let sandbox {
            sandbox.tick(dt: dt, now: Date().timeIntervalSince1970)
            pullSandbox()
        } else if var visual = world.aoeVisual {
            visual.remaining -= dt
            world.aoeVisual = visual.remaining > 0 ? visual : nil
        }
        if mode == .live, hypot(moveX, moveZ) > 0.05 {
            sendLiveMoveIfNeeded()
        }
    }

    private func pullSandbox() {
        guard let sandbox else { return }
        var next = sandbox.world
        next.targetedId = sandbox.world.targetedId
        world = next
        logLines = Array(sandbox.log.suffix(3))
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 3 {
            logLines.removeFirst(logLines.count - 3)
        }
    }
}

/// CADisplayLink needs an NSObject target. The session stays a Swift object.
private final class LoopProxy: NSObject {
    weak var owner: RaidSession?

    init(owner: RaidSession) {
        self.owner = owner
    }

    @objc func step(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            owner?.step(link)
        }
    }
}

enum RaidOrientation {
    static func lockLandscape() {
        AppDelegate.orientationLock = .landscape
        apply(.landscapeRight)
    }

    static func unlock() {
        AppDelegate.orientationLock = .all
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            let root = scene.keyWindow?.rootViewController ?? scene.windows.first?.rootViewController
            root?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            let root = scene.keyWindow?.rootViewController ?? scene.windows.first?.rootViewController
            root?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}
