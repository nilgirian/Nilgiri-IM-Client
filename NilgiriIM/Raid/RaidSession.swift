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

/// Independent orbit for one camera mode. 1st-person and 3rd-person never share this.
struct RaidCameraState: Equatable {
    var yaw: Double
    var pitch: Double
    var zoom: Double

    static let thirdPersonDefault = RaidCameraState(
        yaw: RaidMath.defaultOrbitYaw,
        pitch: RaidMath.defaultThirdPersonElevation,
        zoom: RaidMath.defaultZoom
    )

    static let firstPersonDefault = RaidCameraState(
        yaw: RaidMath.defaultFirstPersonYaw,
        pitch: RaidMath.defaultFirstPersonPitch,
        zoom: RaidMath.defaultZoom
    )
}

/// In-memory message backlog retained while the same live raid is parked or its view is recreated.
@MainActor
final class RaidLogStore {
    private var raidId: String?
    private var playerName: String?
    private var lines: [String] = []
    private var initialized = false
    private var owner: UUID?

    func attach(raidId: String?, playerName: String, owner: UUID) -> [String] {
        let same = raidId != nil && self.raidId == raidId && self.playerName == playerName
        if !same {
            self.raidId = raidId
            self.playerName = playerName
            lines = []
            initialized = false
        }
        self.owner = owner
        return lines
    }

    func owns(_ owner: UUID) -> Bool { self.owner == owner }
    func hasInitialized(_ owner: UUID) -> Bool { owns(owner) && initialized }

    func save(_ lines: [String], owner: UUID) {
        guard owns(owner) else { return }
        self.lines = lines
    }

    func markInitialized(_ owner: UUID) {
        guard owns(owner) else { return }
        initialized = true
    }

    func clear(owner: UUID) {
        guard owns(owner) else { return }
        clear()
    }

    func clear() {
        raidId = nil
        playerName = nil
        lines = []
        initialized = false
        owner = nil
    }

    func clear(ifDifferentFrom raidId: String) {
        if self.raidId != raidId { clear() }
    }
}

/// Shared raid session for the landscape viewport. Sandbox runs locally;
/// live mode speaks `PROTOCOL.md` over WebSocket.
@MainActor
final class RaidSession: ObservableObject {
    @Published var world: RaidWorld
    private static let maxLogLines = 50
    @Published var logLines: [String] = []
    /// Nilgiri-Raid #26: increments when a death line reaches the raid log.
    @Published private(set) var deathBannerID = 0
    /// Nilgiri-Raid #26: `+N XP!` / `LEVEL!` batches from new raid log lines.
    @Published private(set) var progressPulse: ProgressPulse?
    private var progressSerial = 0
    /// Transient connection indicator; never stored in the message backlog.
    @Published private(set) var connectionStatus: String?
    private let logStore: RaidLogStore
    private let logOwner = UUID()
    private var logRaidId: String?
    private var attachedLog = false
    private var awaitingRaidInit = false
    @Published var mode: RaidPlayMode = .sandbox
    @Published var cameraMode: RaidCameraMode = .thirdPerson
    /// 3rd-person orbit. Independent of the 1st-person camera.
    @Published var thirdPersonCamera = RaidCameraState.thirdPersonDefault
    /// 1st-person look. Defaults to yaw `0`, pitch `0` (straight ahead).
    @Published var firstPersonCamera = RaidCameraState.firstPersonDefault
    /// When true, the D-pad orbits the camera instead of moving the player.
    @Published var cameraOrbitActive = false
    @Published var status: String = "Sandbox"
    @Published var liveHost: String = "127.0.0.1"
    @Published var liveToken: String = ""
    @Published var showKeyboard = false
    @Published var commandText = ""
    @Published var ended = false
    /// True when this cover was opened from a `NILGIRI-RAID` handoff.
    let autoJoined: Bool

    let playerName: String
    private var sandbox: RaidSandboxEngine?
    private var socket: RaidWebSocketClient?
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var moveX = 0.0
    private var moveZ = 0.0
    private var padX = 0.0
    private var padY = 0.0
    /// Lateral strafe: `+1` Right, `-1` Left. Facing stays put.
    private var strafe = 0.0
    /// Mac keyboard only (arrow keys / X / Y). Kept apart from the pad and
    /// strafe buttons so releasing one control never cancels another.
    private var keyPadX = 0.0
    private var keyPadY = 0.0
    private var keyStrafe = 0.0
    private var steerFacing = 0.0
    private var lastSentMove = (dx: 0.0, dz: 0.0)
    private var lastMoveSentAt: TimeInterval = 0

    var liveMoveX: Double { moveX }
    var liveMoveZ: Double { moveZ }
    var liveFacing: Double { steerFacing }
    private var lastSentFacing: Double?
    var onDismiss: (() -> Void)?
    var onLiveFrame: (() -> Void)?
    /// Predicted local-player position, attached to the stop move so the server can settle where the client stopped.
    var localStopPositionProvider: (() -> (x: Double, z: Double)?)?
    /// Death clip progress of the local model, read from the loaded clip by the scene.
    var deathClipProgressProvider: (() -> RaidDeathClipProgress?)?
    /// The local player died in this live raid (death event, dead flag, own corpse, or death line).
    private(set) var localPlayerDied = false
    /// The raid view is being held open after the local player's death.
    @Published private(set) var deathExitPending = false
    /// Keeps the red death banner fully visible through the deferred exit and
    /// the closing transition. Cleared only when another raid or the sandbox starts.
    @Published private(set) var holdsDeathBanner = false
    private var deathExitTask: Task<Void, Never>?
    private var deathExitStartedAt: TimeInterval?
    private var deathExitScheduledDelay: TimeInterval = 0
    private var lastSelfSnapshot: RaidEntity?
    private var deathBannerShownInRaid = false
    private var liveRaidId: String?
    private var autoReturnOnEnd = false
    private var returnTask: Task<Void, Never>?

    init(playerName: String, handoff: RaidHandoffPayload? = nil, connectedIMHost: String? = nil, logStore: RaidLogStore? = nil) {
        self.logStore = logStore ?? RaidLaunchStore.logStore
        self.playerName = playerName
        self.autoJoined = handoff != nil
        self.world = .room1202Sandbox(playerName: playerName)
        if let handoff {
            startLive(handoff: handoff, connectedIMHost: connectedIMHost)
        } else {
            startSandbox()
        }
    }

    deinit {
        displayLink?.invalidate()
    }

    func startSandbox() {
        if mode == .live || attachedLog {
            logStore.clear(owner: logOwner)
        }
        attachedLog = false
        logRaidId = nil
        awaitingRaidInit = false
        connectionStatus = nil
        cancelAutoReturn()
        holdsDeathBanner = false
        stopLive()
        mode = .sandbox
        ended = false
        autoReturnOnEnd = false
        liveRaidId = nil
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
        logLines = Array(engine.log.suffix(Self.maxLogLines))
        resetCameraLock()
        padX = 0
        padY = 0
        strafe = 0
        keyPadX = 0
        keyPadY = 0
        keyStrafe = 0
        steerFacing = world.selfPlayer?.facing ?? 0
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
        autoReturnOnEnd = true
        connectLive(url: url, token: token, raidId: liveRaidId)
    }

    /// Join from a MUD handoff: resolve `ws_url`, then authenticate with the
    /// one-time join token. The Raid Service expects `auth` as the first frame.
    func startLive(handoff: RaidHandoffPayload, connectedIMHost: String?) {
        liveRaidId = handoff.raidId
        attachLog(raidId: handoff.raidId)
        liveToken = handoff.joinToken
        autoReturnOnEnd = true
        guard let url = handoff.resolvedWebSocketURL(connectedIMHost: connectedIMHost) else {
            status = "Raid host missing"
            awaitingRaidInit = false
            connectionStatus = nil
            appendLog("Raid host missing.")
            scheduleAutoReturn(reason: "missing host")
            return
        }
        if let host = url.host {
            liveHost = host
        }
        connectLive(url: url, token: handoff.joinToken, raidId: handoff.raidId)
    }

    private func connectLive(url: URL, token: String, raidId: String?) {
        cancelAutoReturn()
        cancelDeathExit()
        holdsDeathBanner = false
        localPlayerDied = false
        lastSelfSnapshot = nil
        deathBannerShownInRaid = false
        sandbox = nil
        mode = .live
        ended = false
        liveRaidId = raidId
        attachLog(raidId: raidId)
        status = "Connecting…"
        awaitingRaidInit = true
        connectionStatus = logLines.isEmpty ? "Connecting…" : "Reconnecting…"
        let client = RaidWebSocketClient()
        client.onStatus = { [weak self, weak client] line in
            Task { @MainActor in
                guard let self, let client, self.socket === client else { return }
                self.receiveSocketStatus(line)
            }
        }
        client.onClosed = { [weak self, weak client] reason in
            Task { @MainActor in
                guard let self, let client, self.socket === client else { return }
                self.status = "Disconnected"
                self.awaitingRaidInit = false
                self.connectionStatus = nil
                self.appendLog(reason)
                if self.autoReturnOnEnd, self.ended == false {
                    self.ended = true
                    if self.localPlayerDied {
                        self.beginDeathExit()
                    } else {
                        self.scheduleAutoReturn(reason: "disconnect")
                    }
                }
            }
        }
        client.onInbound = { [weak self] inbound in
            Task { @MainActor in
                self?.handle(inbound)
            }
        }
        socket = client
        resetCameraLock()
        padX = 0
        padY = 0
        strafe = 0
        keyPadX = 0
        keyPadY = 0
        keyStrafe = 0
        steerFacing = world.selfPlayer?.facing ?? 0
        lastSentFacing = nil
        setMove(dx: 0, dz: 0)
        client.connect(url: url, token: token, raidId: raidId, playerName: playerName)
        startLoop()
    }

    func stopLive() {
        socket?.disconnect(reason: nil)
        socket = nil
    }

    func shutdown() {
        cancelAutoReturn()
        cancelDeathExit()
        displayLink?.invalidate()
        displayLink = nil
        stopLive()
        sandbox = nil
    }

    /// D-pad axes: `padX > 0` is Right, `padY > 0` is Up.
    /// Camera-orbit mode uses these to move the camera; otherwise they steer the player.
    func setPadMove(padX: Double, padY: Double) {
        if deathExitPending { return }
        self.padX = padX
        self.padY = padY
        if cameraOrbitActive || controlsIdle {
            applyControls(dt: 0)
        }
    }

    /// Mac keyboard steering, same axes as the pad and strafe buttons:
    /// `padX > 0` turns right, `padY > 0` walks forward, `strafe > 0` strafes right.
    /// Always steers the player, even while the pad is in camera-orbit mode.
    func setMacKeyboardMove(padX: Double, padY: Double, strafe: Double) {
        if deathExitPending { return }
        keyPadX = RaidMath.clamp(padX, min: -1, max: 1)
        keyPadY = RaidMath.clamp(padY, min: -1, max: 1)
        keyStrafe = RaidMath.clamp(strafe, min: -1, max: 1)
        applyControls(dt: 0)
    }

    private var combinedPadX: Double { RaidMath.clamp(padX + keyPadX, min: -1, max: 1) }
    private var combinedPadY: Double { RaidMath.clamp(padY + keyPadY, min: -1, max: 1) }
    private var combinedStrafe: Double { RaidMath.clamp(strafe + keyStrafe, min: -1, max: 1) }
    private var keyboardIdle: Bool {
        abs(keyPadX) < 1e-9 && abs(keyPadY) < 1e-9 && abs(keyStrafe) < 1e-9
    }

    /// Press-and-hold strafe. `strafe > 0` is Right. Does not change facing.
    func setStrafe(_ strafe: Double) {
        if deathExitPending { return }
        self.strafe = RaidMath.clamp(strafe, min: -1, max: 1)
        applyControls(dt: 0)
    }

    private var controlsIdle: Bool {
        abs(padX) < 1e-9 && abs(padY) < 1e-9 && abs(strafe) < 1e-9 && keyboardIdle
    }

    func toggleCameraOrbit() {
        cameraOrbitActive.toggle()
        if cameraOrbitActive {
            setMove(dx: 0, dz: 0)
            sandbox?.setFacing(steerFacing)
        } else {
            applyControls(dt: 0)
        }
    }

    /// Offset from `player.facing` for the active camera. `0` looks along facing.
    var orbitYaw: Double {
        get { activeCamera.yaw }
        set { updateActiveCamera { $0.yaw = RaidMath.wrapAngle(newValue) } }
    }

    /// Active-mode pitch. 3rd-person elevation, or 1st-person look pitch.
    var orbitPitch: Double {
        get { activeCamera.pitch }
        set {
            updateActiveCamera {
                $0.pitch = RaidMath.clampOrbitPitch(newValue, firstPerson: cameraMode == .firstPerson)
            }
        }
    }

    /// Active-mode zoom. 3rd-person `1.0` is a ~31.11 ft radius (25 ft high at 45°).
    /// 1st-person `1.0` is a ~113.82° horizontal FOV.
    var zoom: Double {
        get { activeCamera.zoom }
        set { setZoom(newValue) }
    }

    /// Snap only the active camera back to its own default and leave orbit mode.
    /// 3rd-person restores 45° / 25 ft behind the player. 1st-person looks straight ahead.
    func resetCamera() {
        if cameraMode == .firstPerson {
            firstPersonCamera = .firstPersonDefault
        } else {
            thirdPersonCamera = .thirdPersonDefault
        }
        cameraOrbitActive = false
    }

    func setZoom(_ next: Double) {
        let clamped = cameraMode == .firstPerson ? RaidMath.clampFirstPersonZoom(next) : RaidMath.clampZoom(next)
        updateActiveCamera { $0.zoom = clamped }
    }

    func adjustOrbitYaw(by delta: Double) {
        orbitYaw = orbitYaw + delta
    }

    func adjustOrbitPitch(by delta: Double) {
        orbitPitch = orbitPitch + delta
    }

    func setMove(dx: Double, dz: Double) {
        let normalized = RaidMath.normalizeMove(dx: dx, dz: dz)
        moveX = normalized.dx
        moveZ = normalized.dz
        sandbox?.setMove(dx: moveX, dz: moveZ)
        sandbox?.setFacing(steerFacing)
        if mode == .live {
            sendLiveMoveIfNeeded()
        }
    }

    private func resetCameraLock() {
        thirdPersonCamera = .thirdPersonDefault
        firstPersonCamera = .firstPersonDefault
        cameraOrbitActive = false
    }

    private var activeCamera: RaidCameraState {
        cameraMode == .firstPerson ? firstPersonCamera : thirdPersonCamera
    }

    private func updateActiveCamera(_ mutate: (inout RaidCameraState) -> Void) {
        if cameraMode == .firstPerson {
            var next = firstPersonCamera
            mutate(&next)
            firstPersonCamera = next
        } else {
            var next = thirdPersonCamera
            mutate(&next)
            thirdPersonCamera = next
        }
    }

    /// Integrate D-pad steering or camera orbit for this frame.
    private func applyControls(dt: Double) {
        if cameraOrbitActive {
            if dt > 0 {
                let next = RaidMath.applyCameraOrbit(
                    padX: padX,
                    padY: padY,
                    orbitYaw: orbitYaw,
                    orbitPitch: orbitPitch,
                    dt: dt,
                    firstPerson: cameraMode == .firstPerson
                )
                orbitYaw = next.orbitYaw
                orbitPitch = next.orbitPitch
            }
            if keyboardIdle {
                setMove(dx: 0, dz: 0)
                return
            }
            // The pad is steering the camera; the Mac keyboard still moves the player.
            applyPlayerSteer(padX: keyPadX, padY: keyPadY, strafe: keyStrafe, dt: dt)
            return
        }

        if let player = world.selfPlayer, player.movementLocked {
            setMove(dx: 0, dz: 0)
            return
        }

        applyPlayerSteer(padX: combinedPadX, padY: combinedPadY, strafe: combinedStrafe, dt: dt)
    }

    /// Tank steering shared by the pad, strafe buttons, and Mac keyboard.
    private func applyPlayerSteer(padX: Double, padY: Double, strafe: Double, dt: Double) {
        if let player = world.selfPlayer, player.movementLocked {
            setMove(dx: 0, dz: 0)
            return
        }
        if dt > 0 {
            let steered = RaidMath.applyTankSteerAndStrafe(
                facing: steerFacing,
                padX: padX,
                padY: padY,
                strafe: strafe,
                dt: dt
            )
            steerFacing = steered.facing
            setMove(dx: steered.dx, dz: steered.dz)
            if mode == .live, var livePlayer = world.selfPlayer,
               abs(RaidMath.wrapAngle(livePlayer.facing - steerFacing)) > 1e-5 {
                livePlayer.facing = steerFacing
                world.replace(livePlayer)
            }
            return
        }

        let steered = RaidMath.applyTankSteerAndStrafe(
            facing: steerFacing,
            padX: 0,
            padY: padY,
            strafe: strafe,
            dt: 0
        )
        setMove(dx: steered.dx, dz: steered.dz)
    }

    func tapEntity(_ id: String) {
        if deathExitPending { return }
        if mode == .sandbox {
            sandbox?.tap(entityId: id, now: Date().timeIntervalSince1970)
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
        if deathExitPending { return }
        if mode == .sandbox {
            sandbox?.hotButton(name, now: Date().timeIntervalSince1970)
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
        if deathExitPending { return }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty == false else { return }
        if mode == .sandbox {
            sandbox?.command(text, now: Date().timeIntervalSince1970)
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

    // MARK: - Death exit delay

    /// Holds the raid view after the local player's death until the death
    /// animation has finished plus one second (at most six seconds), then
    /// returns to chat. The socket is already closed; only the visuals stay.
    private func beginDeathExit() {
        guard deathExitPending == false else { return }
        cancelAutoReturn()
        deathExitPending = true
        holdsDeathBanner = true
        deathExitStartedAt = Date().timeIntervalSince1970
        ended = true
        freezeInputForDeath()
        keepLocalBodyForDeath()
        showDeathBannerIfNeeded()
        stopLive()
        scheduleDeathExit()
        // The model starts its death clip on the next rendered frame; re-time once it is known.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, self.deathExitPending else { return }
            self.scheduleDeathExit()
        }
    }

    private func scheduleDeathExit() {
        guard deathExitPending, let started = deathExitStartedAt else { return }
        let progress = deathClipProgressProvider?()
        let delay = RaidDeathExit.delay(clipDuration: progress?.duration, elapsed: progress?.elapsed ?? 0)
        let elapsedSinceDeath = max(0, Date().timeIntervalSince1970 - started)
        // Never stay longer than the cap measured from the death itself.
        let target = min(elapsedSinceDeath + delay, RaidDeathExit.maximumDelay)
        if deathExitTask != nil, target <= deathExitScheduledDelay + 0.05 {
            return
        }
        deathExitTask?.cancel()
        deathExitScheduledDelay = target
        let wait = max(0, target - elapsedSinceDeath)
        deathExitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard Task.isCancelled == false, let self, self.deathExitPending else { return }
            self.deathExitPending = false
            self.deathExitTask = nil
            self.dismiss()
        }
    }

    private func cancelDeathExit() {
        deathExitTask?.cancel()
        deathExitTask = nil
        deathExitPending = false
        deathExitStartedAt = nil
        deathExitScheduledDelay = 0
    }

    private func freezeInputForDeath() {
        padX = 0
        padY = 0
        strafe = 0
        keyPadX = 0
        keyPadY = 0
        keyStrafe = 0
        setMove(dx: 0, dz: 0)
    }

    /// Puts the local body back in the scene as a dead player when the server
    /// already removed it (a death while others still live replaces it with a
    /// corpse), so the death animation plays on the local model.
    private func keepLocalBodyForDeath() {
        let selfId = world.selfId
        guard selfId.isEmpty == false else { return }
        if var player = world.selfPlayer {
            if player.isDead == false || player.animState != .death {
                player.flags.append(RaidFlag.dead)
                player.animState = .death
                world.replace(player)
            }
            lastSelfSnapshot = player
            return
        }
        guard var body = lastSelfSnapshot else { return }
        if body.flags.contains(RaidFlag.dead) == false {
            body.flags.append(RaidFlag.dead)
        }
        body.animState = .death
        let corpseId = "corpse-" + selfId
        world.entities.removeAll { $0.id == corpseId }
        world.entities.append(body)
        lastSelfSnapshot = body
    }

    private func noteLocalDeathIfNeeded() {
        guard mode == .live, let player = world.selfPlayer else { return }
        if player.isDead || player.animState == .death {
            localPlayerDied = true
        }
    }

    /// Shows the red banner once for this death, unless the raid log already did.
    private func showDeathBannerIfNeeded() {
        guard deathBannerShownInRaid == false else { return }
        deathBannerShownInRaid = true
        _ = RaidBannerLedger.shared.raidShows("Sorry, you are dead.")
        deathBannerID += 1
    }

    private func scheduleAutoReturn(reason: String) {
        guard autoReturnOnEnd else { return }
        cancelAutoReturn()
        returnTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1400))
            guard Task.isCancelled == false else { return }
            self.dismiss()
        }
        _ = reason
    }

    private func cancelAutoReturn() {
        returnTask?.cancel()
        returnTask = nil
    }

    // MARK: - Live inbound

    private func handle(_ inbound: RaidInbound) {
        switch inbound {
        case .raidInit(let message):
            let entities = message.entities.map { $0.asEntity() }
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
                roomNorthHeading: RaidWorld.northHeading(
                    startX: message.start.x,
                    startZ: message.start.z,
                    entities: entities
                ),
                tickHz: message.tickHz,
                tick: 0,
                entities: entities,
                targetedId: nil,
                aoeVisual: nil,
                attackFlashUntil: [:]
            )
            world.walkSpeed = RaidMath.resolvedWalkSpeed(message.walkSpeed)
            world.mobWalkSpeed = RaidMath.resolvedMobWalkSpeed(message.mobWalkSpeed)
            status = "Live · room \(message.roomId)"
            steerFacing = world.selfPlayer?.facing ?? 0
            awaitingRaidInit = false
            connectionStatus = nil
            if !attachedLog || logRaidId != message.raidId {
                let unboundLines = logRaidId == nil ? logLines : []
                attachLog(raidId: message.raidId)
                if !unboundLines.isEmpty {
                    logLines.append(contentsOf: unboundLines)
                    logLines = Array(logLines.suffix(Self.maxLogLines))
                    logStore.save(logLines, owner: logOwner)
                }
            }
            if !logStore.hasInitialized(logOwner), logStore.owns(logOwner) {
                logStore.markInitialized(logOwner)
                appendLog("Raid started.")
            }
            if let player = world.selfPlayer {
                lastSelfSnapshot = player
                if player.isDead || player.animState == .death { localPlayerDied = true }
            }
        case .stateTick(let message):
            world.tick = message.tick
            mergeTick(message.entities.map { $0.asEntity() }, now: Date().timeIntervalSince1970)
        case .event(let message):
            handleEvent(message)
        case .text(let message):
            for line in message.lines {
                appendLog(line)
            }
        case .raidEnd(let message):
            ended = true
            status = "Raid ended"
            awaitingRaidInit = false
            connectionStatus = nil
            appendLog("Raid ended (\(message.reason)).")
            logStore.clear(owner: logOwner)
            noteLocalDeathIfNeeded()
            if localPlayerDied, mode == .live {
                beginDeathExit()
                return
            }
            stopLive()
            scheduleAutoReturn(reason: message.reason)
        case .pong:
            break
        case .combatResult(let message):
            let now = Date().timeIntervalSince1970
            var noted: Set<String> = []
            for hit in message.hits {
                if let source = hit.sourceId, noted.insert(source).inserted {
                    world.noteMelee(source)
                }
                if let source = hit.sourceId, hit.targetId == world.selfId {
                    world.flashAttacker(source, now: now)
                }
            }
            if let text = message.message {
                appendLog(text)
            }
        case .spellResult(let message):
            let now = Date().timeIntervalSince1970
            if let source = message.sourceId {
                world.noteCast(source)
                if message.targetIds.contains(world.selfId) {
                    world.flashAttacker(source, now: now)
                }
            }
            if let text = message.message {
                appendLog(text)
            }
        case .commandResult(let message):
            if let text = message.text {
                appendLog(text)
            }
        }
    }

    private func mergeTick(_ incoming: [RaidEntity], now: TimeInterval) {
        let previous = Dictionary(uniqueKeysWithValues: world.entities.map { ($0.id, $0) })
        let previousSelfHp = world.selfPlayer?.hp
        var next = world.entities
        let ids = Set(incoming.map(\.id))
        next.removeAll { ids.contains($0.id) == false }
        for entity in incoming {
            if let index = next.firstIndex(where: { $0.id == entity.id }) {
                // Keep a known sex if a later update leaves it out.
                if entity.sex == nil, let sex = next[index].sex {
                    var kept = entity
                    kept.sex = sex
                    next[index] = kept
                } else {
                    next[index] = entity
                }
            } else {
                next.append(entity)
            }
        }
        world.entities = next
        if mode == .live {
            if let player = world.selfPlayer {
                lastSelfSnapshot = player
                if player.isDead || player.animState == .death { localPlayerDied = true }
            } else if world.entities.contains(where: { $0.id == "corpse-" + world.selfId }) {
                // A dead player who is removed while others live leaves their own corpse behind.
                localPlayerDied = true
            }
            if deathExitPending {
                keepLocalBodyForDeath()
            }
        }
        if let targeted = world.targetedId, world.entity(id: targeted) == nil {
            world.targetedId = nil
        }
        if mode == .live, var player = world.selfPlayer, player.movementLocked == false {
            player.facing = steerFacing
            world.replace(player)
        }
        noteLiveAttacks(previous: previous, previousSelfHp: previousSelfHp, now: now)
        world.expireAttackFlashes(now: now)
    }

    /// Flash another character who just entered `.attack` / `.cast` against the local player.
    private func noteLiveAttacks(
        previous: [String: RaidEntity],
        previousSelfHp: Double?,
        now: TimeInterval
    ) {
        guard let player = world.selfPlayer else { return }
        let hpDropped = (previousSelfHp ?? player.hp ?? 0) > (player.hp ?? 0) + 1e-9
        for entity in world.entities {
            let prior = previous[entity.id]
            let enteredAttack = entity.animState == .attack && prior?.animState != .attack
            let enteredCast = entity.animState == .cast && prior?.animState != .cast
            guard enteredAttack || enteredCast else { continue }
            if enteredAttack { world.noteMelee(entity.id) }
            if enteredCast { world.noteCast(entity.id) }
            guard entity.id != world.selfId else { continue }
            let facingSelf = RaidMath.isFacing(
                fromX: entity.x, fromZ: entity.z, facing: entity.facing,
                targetX: player.x, targetZ: player.z
            )
            let inMelee = RaidMath.circlesInMeleeReach(
                x1: player.x, z1: player.z, r1: player.radius,
                x2: entity.x, z2: entity.z, r2: entity.radius
            )
            if facingSelf || inMelee || hpDropped {
                world.flashAttacker(entity.id, now: now)
            }
        }
    }

    /// Counts live swings/casts from events so animations fire on every combat round even while anim_state stays attack.
    private func noteEventAction(_ event: RaidEventMessage) {
        guard let source = event.sourceId else { return }
        if event.kind == "spell_result" || event.spell != nil {
            world.noteCast(source)
        } else {
            world.noteMelee(source)
        }
    }

    private func flashAttackerIfHittingSelf(_ event: RaidEventMessage, now: TimeInterval) {
        guard let sourceId = event.sourceId, sourceId != world.selfId else { return }
        let hitSelf = event.targetId == world.selfId
            || event.playerId == world.selfId
            || (event.hitIds?.contains(world.selfId) == true)
        if hitSelf {
            world.flashAttacker(sourceId, now: now)
        }
    }

    private func handleEvent(_ event: RaidEventMessage) {
        let now = Date().timeIntervalSince1970
        switch event.kind {
        case "combat_result", "spell_result", "combat_hit", "combat_miss":
            noteEventAction(event)
            if event.kind != "combat_miss" {
                flashAttackerIfHittingSelf(event, now: now)
            }
            if let message = event.message {
                appendLog(message)
            }
        case "spell":
            if let sourceId = event.sourceId {
                world.noteCast(sourceId)
            }
            flashAttackerIfHittingSelf(event, now: now)
            if let message = event.message {
                appendLog(message)
            }
        case "spell_aoe":
            if let sourceId = event.sourceId {
                world.noteCast(sourceId)
            }
            flashAttackerIfHittingSelf(event, now: now)
            if let sourceId = event.sourceId, let source = world.entity(id: sourceId) {
                world.aoeVisual = RaidAoEVisual(
                    sourceId: sourceId,
                    x: source.x,
                    z: source.z,
                    radius: event.radius ?? RaidMath.aoeRadius,
                    remaining: 1.2
                )
            }
            break
        case "action_rejected":
            appendLog(event.message ?? event.code ?? "Action rejected.")
        case "petrify":
            appendLog("A player turns to stone.")
        case "reconnect":
            appendLog("A player reconnects.")
        case "death":
            // The raid service names the fallen entity; the local player's death
            // holds the raid view open when the raid ends right after.
            if mode == .live, let id = event.entityId, id == world.selfId {
                localPlayerDied = true
            }
        case "boss_down", "loot", "pickup", "use":
            // Neo-Nilgiri relays the real death, loot, pickup, and use messages verbatim.
            break
        default:
            if let message = event.message {
                appendLog(message)
            }
        }
    }

    private func sendLiveMoveIfNeeded(now: TimeInterval = Date().timeIntervalSince1970) {
        let facing = steerFacing
        let moving = hypot(moveX, moveZ) > 0.05
        let wasMoving = hypot(lastSentMove.dx, lastSentMove.dz) > 0.05
        let moveChanged = abs(moveX - lastSentMove.dx) > 0.01
            || abs(moveZ - lastSentMove.dz) > 0.01
            || (moving != wasMoving)
        let facingChanged = lastSentFacing.map { abs(RaidMath.wrapAngle(facing - $0)) > 0.01 } ?? true
        let elapsed = now - lastMoveSentAt
        if moveChanged || (facingChanged && elapsed >= 0.033) || (moving && elapsed >= 0.20) {
            let stop = !moving && wasMoving ? localStopPositionProvider?() : nil
            socket?.sendMove(dx: moveX, dz: moveZ, facing: facing, x: stop?.x, z: stop?.z)
            lastSentMove = (moveX, moveZ)
            lastSentFacing = facing
            lastMoveSentAt = now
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
        if RaidMacControls.isRunningOnMac {
            RaidMacKeyboardRouter.shared.pollForFrame()
        }
        applyControls(dt: dt)
        if mode == .sandbox, let sandbox {
            sandbox.tick(dt: dt, now: Date().timeIntervalSince1970)
            pullSandbox()
            if let facing = world.selfPlayer?.facing {
                steerFacing = facing
            }
        } else if var visual = world.aoeVisual {
            visual.remaining -= dt
            world.aoeVisual = visual.remaining > 0 ? visual : nil
        }
        if mode == .live {
            if !world.attackFlashUntil.isEmpty {
                world.expireAttackFlashes(now: Date().timeIntervalSince1970)
            }
            onLiveFrame?()
        }
    }

    private func pullSandbox() {
        guard let sandbox else { return }
        var next = sandbox.world
        next.targetedId = sandbox.world.targetedId
        world = next
        logLines = Array(sandbox.log.suffix(Self.maxLogLines))
    }

    private func appendLog(_ line: String) {
        let parts = line.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { $0.trimmingCharacters(in: .whitespaces).isEmpty == false }
        guard parts.isEmpty == false else { return }
        logLines.append(contentsOf: parts)
        noteBanners(parts)
        if logLines.count > Self.maxLogLines {
            logLines.removeFirst(logLines.count - Self.maxLogLines)
        }
        if attachedLog {
            logStore.save(logLines, owner: logOwner)
        }
    }

    /// Nilgiri-Raid #26: flash death / XP / level banners in the raid view as
    /// the lines arrive, and record them so the IM text view does not flash
    /// the same lines again later. Restored backlog lines do not come here.
    private func noteBanners(_ parts: [String]) {
        var awards: [String] = []
        for part in parts {
            if mode == .live, RaidDeathExit.isLocalDeathLine(part) {
                localPlayerDied = true
            }
            for banner in RaidBannerLedger.shared.raidShows(part) {
                if banner == "YOU ARE DEAD!" {
                    if deathExitPending, deathBannerShownInRaid {
                        // Already shown when the death exit began.
                        continue
                    }
                    deathBannerShownInRaid = true
                    deathBannerID += 1
                } else {
                    awards.append(banner)
                }
            }
        }
        guard awards.isEmpty == false else { return }
        progressSerial += 1
        progressPulse = ProgressPulse.appending(id: progressSerial, messages: awards, to: progressPulse)
    }

    private func attachLog(raidId: String?) {
        let id = raidId?.isEmpty == false ? raidId : nil
        // Reconnecting this session must not discard messages received before raid_init.
        if attachedLog, logRaidId == id, !ended, logStore.owns(logOwner) {
            logStore.save(logLines, owner: logOwner)
            return
        }
        logLines = logStore.attach(raidId: id, playerName: playerName, owner: logOwner)
        logRaidId = id
        attachedLog = true
    }

    func receiveSocketStatus(_ line: String) {
        if line.hasPrefix("Connecting to ") || line == "Raid socket open. Authenticating…" {
            if awaitingRaidInit {
                status = line
            }
            return
        }
        status = line
        appendLog(line)
    }

    func receiveInboundForTesting(_ inbound: RaidInbound) {
        handle(inbound)
    }

    func useLiveModeForTesting() {
        mode = .live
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

/// Orientation the raid locks to while it is open. Landscape since Phase 1.
/// To lock portrait instead, set both values to .portrait.
enum RaidOrientationChoice {
    static let raidMask: UIInterfaceOrientationMask = .landscape
    static let raidGeometry: UIInterfaceOrientationMask = .landscape
    /// Geometry requested when leaving the raid, so chat comes back in portrait.
    static let exitGeometry: UIInterfaceOrientationMask = .portrait
}

enum RaidOrientationMode: Equatable {
    case play
    case raid
}

/// Lock and unlock decisions for the raid cover. UIKit calls stay in RaidOrientation.
struct RaidOrientationState: Equatable {
    private(set) var mode: RaidOrientationMode = .play
    private(set) var presentationID: String?

    /// A raid cover is showing, or a newer handoff replaced the one on screen.
    @discardableResult
    mutating func raidPresented(id: String) -> RaidOrientationMode {
        mode = .raid
        presentationID = id
        return .raid
    }

    /// The cover closed, or an older raid view disappeared.
    /// Returns false when id belongs to an older presentation that a newer raid already replaced,
    /// so that stale dismiss must not restore the play orientation.
    @discardableResult
    mutating func raidDismissed(id: String?) -> Bool {
        if mode == .raid, let id, let current = presentationID, id != current {
            return false
        }
        mode = .play
        presentationID = nil
        return true
    }

    /// Returning to the foreground reapplies the lock if the raid is still presented.
    func foregroundMode(raidPresented: Bool) -> RaidOrientationMode {
        raidPresented ? .raid : mode
    }
}

enum RaidOrientation {
    private(set) static var state = RaidOrientationState()

    static func lockLandscape() {
        applyRaidLock()
    }

    static func raidPresented(id: String) {
        state.raidPresented(id: id)
        applyRaidLock()
    }

    static func unlock() {
        AppDelegate.orientationLock = .all
        notifySupportedOrientationsChanged()
    }

    /// Leave raid mode and put the phone back in portrait for chat.
    /// Pass the presentation that is closing so a stale dismiss cannot unlock a newer raid.
    static func restorePlay(ifPresentationID id: String? = nil) {
        guard state.raidDismissed(id: id) else {
            applyRaidLock()
            return
        }
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        AppDelegate.orientationLock = phone ? .portrait : .all
        apply(RaidOrientationChoice.exitGeometry)
        // Chat itself is free to rotate; the geometry request above is what returns it to portrait.
        AppDelegate.orientationLock = .all
        notifySupportedOrientationsChanged()
    }

    static func sceneBecameActive(raidPresented: Bool, presentationID: String) {
        if raidPresented {
            state.raidPresented(id: presentationID)
            applyRaidLock()
        } else if state.mode == .raid {
            restorePlay()
        }
    }

    private static func applyRaidLock() {
        AppDelegate.orientationLock = RaidOrientationChoice.raidMask
        apply(RaidOrientationChoice.raidGeometry)
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        }
        notifySupportedOrientationsChanged()
    }

    private static func notifySupportedOrientationsChanged() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            let root = scene.keyWindow?.rootViewController ?? scene.windows.first?.rootViewController
            root?.setNeedsUpdateOfSupportedInterfaceOrientations()
            root?.presentedViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}
