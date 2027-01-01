import Foundation
import simd

/// What the scene observed about one character since the previous frame.
struct RaidAnimationObservation {
    /// Seconds since the previous update.
    var dt: Double
    /// Horizontal speed in world units (ft) per second, from position change.
    var speed: Double
    /// Movement direction relative to facing, radians. 0 = straight ahead, +π/2 = strafe right.
    var moveAngle: Double
    var isMoving: Bool
    var animState: RaidAnimState
    var isDead: Bool
    var hp: Double?
    /// When true on a newly spawned fallen entity (e.g. a corpse that just replaced a dying mob or player),
    /// play a random Death clip from t = 0 instead of snapping to the end pose.
    var playDeathFromStart: Bool = false
    /// Ground speed (ft/s) at which this character's Walk clip, played at rate 1, keeps its planted foot still.
    var naturalWalkSpeed: Double = RaidGait.paladinWalk
    /// Same for the strafe clips (average of left and right).
    var naturalStrafeSpeed: Double = RaidGait.paladinStrafe
    /// Monotonic melee swing counter for this entity (from RaidWorld.meleeSerial).
    var meleeSerial: Int = 0
    /// Monotonic spell cast counter for this entity (from RaidWorld.castSerial).
    var castSerial: Int = 0
}

/// Natural ground speeds (ft/s) of the in-place Mixamo locomotion clips at playback rate 1x.
///
/// Measured from the planted foot's backward slide during stance after retargeting the shared
/// Paladin clips onto each model, scaled to game feet (6 ft player / 1.73 m Paladin).
/// Walk clip: 1.10 s cycle. Paladin about 4.8, Arissa about 5.0, Generic NPC about 4.2 ft/s.
enum RaidGait {
    static let paladinWalk = 4.8
    static let arissaWalk = 5.0
    static let genericWalk = 4.2
    static let paladinStrafe = 4.0
    static let arissaStrafe = 4.3
    static let genericStrafe = 3.9

    static let minRate = 0.6
    static let maxRate = 3.0
    /// Time constant (s) of the exponential smoothing applied to the playback rate.
    static let rateSmoothing = 0.15

    /// sizeMultiplier is the model scale relative to normal (bosses are 2x), which scales stride length.
    static func naturalWalkSpeed(for model: RaidCharacterModel, sizeMultiplier: Float = 1) -> Double {
        let base: Double
        switch model {
        case .paladin: base = paladinWalk
        case .arissa: base = arissaWalk
        case .genericNPC: base = genericWalk
        }
        return base * Double(max(sizeMultiplier, 0.1))
    }

    static func naturalStrafeSpeed(for model: RaidCharacterModel, sizeMultiplier: Float = 1) -> Double {
        let base: Double
        switch model {
        case .paladin: base = paladinStrafe
        case .arissa: base = arissaStrafe
        case .genericNPC: base = genericStrafe
        }
        return base * Double(max(sizeMultiplier, 0.1))
    }

    /// Playback rate that matches foot cadence to ground speed, clamped to a sane range.
    static func playbackRate(groundSpeed: Double, naturalSpeed: Double) -> Double {
        guard groundSpeed.isFinite, naturalSpeed.isFinite, naturalSpeed > 0, groundSpeed > 0 else { return 1 }
        return min(max(groundSpeed / naturalSpeed, minRate), maxRate)
    }

    /// Exponential approach of current toward target over dt seconds.
    static func smoothRate(current: Double, target: Double, dt: Double) -> Double {
        guard dt > 0 else { return current }
        let alpha = 1 - exp(-dt / rateSmoothing)
        return current + (target - current) * alpha
    }
}

enum RaidLocomotion: Equatable {
    case idle
    case walk
    case strafeLeft
    case strafeRight
}

/// Pure animation state machine: locomotion loops plus one-shot melee, hit, cast, and death clips.
/// Rendering-free so it can be unit tested.
final class RaidCharacterAnimator {
    static let crossfade: Double = 0.18
    /// Movement within this angle of straight ahead / behind plays Walk.
    static let strafeThreshold = Double.pi / 4
    /// Fallback locomotion speed (ft/s) reported while the server says walk but no movement sample is recent.
    static let referenceWalkSpeed = RaidMath.walkSpeed

    private(set) var current: RaidClip = .idle
    /// Current locomotion playback rate (1 = authored clip speed).
    var playbackRate: Double { currentRate }
    private(set) var currentTime: Double = 0
    private(set) var oneShotActive = false
    private(set) var dead = false
    private var currentRate: Double = 1

    private var previous: RaidClip?
    private var previousTime: Double = 0
    private var previousRate: Double = 1
    private var fadeElapsed: Double = 0

    private var lastAnimState: RaidAnimState?
    private var lastHp: Double?
    private var lastMeleeSerial: Int = 0
    private var lastCastSerial: Int = 0
    private var randomIndex: (Int) -> Int

    init(randomIndex: @escaping (Int) -> Int = { Int.random(in: 0..<$0) }) {
        self.randomIndex = randomIndex
    }

    var isFading: Bool { previous != nil }
    /// Clip the death lift should follow: the outgoing death clip while a fade is still leaving it.
    var liftClip: RaidClip { current }
    var liftTime: Double { currentTime }

    static func locomotion(for observation: RaidAnimationObservation) -> RaidLocomotion {
        guard observation.isMoving else { return .idle }
        let angle = RaidMath.wrapAngle(observation.moveAngle)
        if abs(angle) < strafeThreshold || abs(angle) > Double.pi - strafeThreshold {
            return .walk
        }
        return angle > 0 ? .strafeRight : .strafeLeft
    }

    static func clip(for locomotion: RaidLocomotion) -> RaidClip {
        switch locomotion {
        case .idle: return .idle
        case .walk: return .walk
        case .strafeLeft: return .strafeLeft
        case .strafeRight: return .strafeRight
        }
    }

    private func pick(_ variants: [RaidClip]) -> RaidClip {
        variants[min(max(randomIndex(variants.count), 0), variants.count - 1)]
    }

    /// Starts the character already dead (for example a pre-existing corpse on initial room load).
    func startDead(library: RaidCharacterLibrary) {
        dead = true
        oneShotActive = true
        let clip = pick(RaidClip.deathVariants)
        current = clip
        currentTime = library.clip(clip)?.duration ?? 0
        previous = nil
    }

    /// Plays a random death clip from t = 0 without crossfading from idle (e.g. a corpse that just replaced a dying mob or player).
    func startDeathFromBeginning() {
        dead = true
        oneShotActive = true
        current = pick(RaidClip.deathVariants)
        currentTime = 0
        currentRate = 1
        previous = nil
    }

    func update(_ observation: RaidAnimationObservation, library: RaidCharacterLibrary) {
        let dt = max(0, observation.dt)

        // Detect events from monotonic serials (every combat round) and state edges.
        let firstUpdate = lastAnimState == nil
        let enteredAttack = observation.animState == .attack && lastAnimState != .attack
        let enteredCast = observation.animState == .cast && lastAnimState != .cast
        let triggeredMelee = firstUpdate == false && (observation.meleeSerial > lastMeleeSerial || enteredAttack)
        let triggeredCast = firstUpdate == false && (observation.castSerial > lastCastSerial || enteredCast)
        let damaged: Bool
        if let hp = observation.hp, let last = lastHp {
            damaged = hp < last - 1e-6
        } else {
            damaged = false
        }
        lastAnimState = observation.animState
        lastMeleeSerial = observation.meleeSerial
        lastCastSerial = observation.castSerial
        if let hp = observation.hp { lastHp = hp }

        if observation.isDead {
            if dead == false {
                dead = true
                if firstUpdate {
                    if observation.playDeathFromStart {
                        // Newly spawned corpse after initial load: play the fall and hold the end pose.
                        startDeathFromBeginning()
                    } else {
                        // Pre-existing corpse on initial load: hold the last frame instead of replaying the fall.
                        startDead(library: library)
                    }
                } else {
                    startOneShot(pick(RaidClip.deathVariants))
                }
            }
        } else {
            if dead {
                // Revived.
                dead = false
                oneShotActive = false
                switchTo(.idle)
            }
            if firstUpdate == false {
                if triggeredMelee {
                    startOneShot(pick(RaidClip.meleeVariants))
                } else if triggeredCast {
                    startOneShot(.spellCast)
                } else if damaged {
                    // A hit interrupts swings only when it is not the killing blow (handled above) or the swing's own frame.
                    startOneShot(pick(RaidClip.hitVariants))
                }
            }
        }

        advance(dt: dt, library: library)

        if dead == false {
            if oneShotActive, let data = library.clip(current), currentTime >= data.duration {
                oneShotActive = false
            }
            if oneShotActive == false {
                let locomotion = Self.locomotion(for: observation)
                let wanted = Self.clip(for: locomotion)
                if wanted != current || current.loops == false {
                    switchTo(wanted)
                }
                if locomotion == .walk || locomotion == .strafeLeft || locomotion == .strafeRight {
                    // Drive cadence from ground speed: rate = smoothed speed / clip natural speed.
                    let natural = locomotion == .walk ? observation.naturalWalkSpeed : observation.naturalStrafeSpeed
                    let target = RaidGait.playbackRate(groundSpeed: observation.speed, naturalSpeed: natural)
                    currentRate = RaidGait.smoothRate(current: currentRate, target: target, dt: dt)
                } else {
                    currentRate = 1
                }
            }
        }
    }

    private func startOneShot(_ clip: RaidClip) {
        oneShotActive = true
        switchTo(clip)
        currentRate = 1
    }

    private func switchTo(_ clip: RaidClip) {
        guard clip != current || current.loops == false else { return }
        previous = current
        previousTime = currentTime
        previousRate = currentRate
        fadeElapsed = 0
        current = clip
        currentTime = 0
        // Keep the locomotion rate across walk/strafe changes; idle resets it.
        if clip.loops == false || clip == .idle {
            currentRate = 1
        }
    }

    private func advance(dt: Double, library: RaidCharacterLibrary) {
        currentTime += dt * currentRate
        if let data = library.clip(current) {
            if current.loops, data.duration > 0 {
                currentTime = currentTime.truncatingRemainder(dividingBy: data.duration)
            } else {
                currentTime = min(currentTime, data.duration)
            }
        }
        if previous != nil {
            previousTime += dt * previousRate
            if let p = previous, let data = library.clip(p), p.loops, data.duration > 0 {
                previousTime = previousTime.truncatingRemainder(dividingBy: data.duration)
            }
            fadeElapsed += dt
            if fadeElapsed >= Self.crossfade {
                previous = nil
            }
        }
    }

    /// Current pose in the source (Paladin) rig space, crossfaded.
    func pose(library: RaidCharacterLibrary) -> [String: RaidBonePose]? {
        guard let data = library.clip(current) else { return nil }
        let pose = data.sample(at: currentTime)
        guard let previous, let previousData = library.clip(previous) else { return pose }
        let from = previousData.sample(at: previousTime)
        let weight = Float(min(max(fadeElapsed / Self.crossfade, 0), 1))
        return RaidRetargeter.blend(from: from, to: pose, weight: weight)
    }
}


/// Interpolated position and smoothed locomotion sampled at render rate (e.g. 60 Hz)
/// from discrete authoritative updates (e.g. 25 Hz live server ticks).
struct RaidSmoothedMotion: Equatable {
    var x: Double
    var z: Double
    var speed: Double
    var moveAngle: Double
    var isMoving: Bool
}

/// Pure, rendering-free live position interpolator and velocity smoother.
/// Prevents 60 Hz render frames between 25 Hz server ticks from seeing zero displacement
/// (which would flip the animator Idle↔Walk every frame and spike speed to 2× on tick arrival).
final class RaidEntityMotionSmoother {
    private struct Entry {
        var prevX: Double
        var prevZ: Double
        var targetX: Double
        var targetZ: Double
        var segmentStart: TimeInterval
        var duration: TimeInterval
        var lastMoveAt: TimeInterval?
        var speed: Double
        var vx: Double
        var vz: Double
        var moveAngle: Double
        var lastIngestAt: TimeInterval
    }

    private var entries: [String: Entry] = [:]

    func remove(id: String) {
        entries.removeValue(forKey: id)
    }

    func removeAll() {
        entries.removeAll()
    }

    func ingest(
        id: String,
        x: Double,
        z: Double,
        facing: Double,
        now: TimeInterval,
        tickInterval: TimeInterval,
        interpolate: Bool
    ) {
        let clampedInterval = max(tickInterval, 0.01)
        guard var entry = entries[id] else {
            entries[id] = Entry(
                prevX: x,
                prevZ: z,
                targetX: x,
                targetZ: z,
                segmentStart: now,
                duration: clampedInterval,
                lastMoveAt: nil,
                speed: 0,
                vx: 0,
                vz: 0,
                moveAngle: 0,
                lastIngestAt: now
            )
            return
        }

        let dx = x - entry.targetX
        let dz = z - entry.targetZ
        let dist = hypot(dx, dz)

        if dist >= 20 {
            entry.prevX = x
            entry.prevZ = z
            entry.targetX = x
            entry.targetZ = z
            entry.segmentStart = now
            entry.duration = clampedInterval
            entry.lastMoveAt = nil
            entry.speed = 0
            entry.vx = 0
            entry.vz = 0
            entry.moveAngle = 0
            entry.lastIngestAt = now
            entries[id] = entry
            return
        }

        if !interpolate {
            let dt = now - entry.lastIngestAt
            if dt > 1e-4 {
                let speed = dist / dt
                entry.speed = speed
                entry.vx = dx / dt
                entry.vz = dz / dt
                if dist > 1e-4 {
                    entry.moveAngle = RaidMath.wrapAngle(RaidMath.facing(dx: dx, dz: dz) - facing)
                    entry.lastMoveAt = now
                }
            }
            entry.prevX = x
            entry.prevZ = z
            entry.targetX = x
            entry.targetZ = z
            entry.segmentStart = now
            entry.duration = clampedInterval
            entry.lastIngestAt = now
            entries[id] = entry
            return
        }

        if dist > 1e-4 {
            let cur = interpolatedPosition(entry: entry, now: now, extrapolate: false, tickInterval: clampedInterval)
            let sampleDt: TimeInterval
            if let lastMove = entry.lastMoveAt {
                sampleDt = min(max(now - lastMove, clampedInterval * 0.5), 0.25)
            } else {
                sampleDt = clampedInterval
            }
            let rawSpeed = dist / sampleDt
            let clampedSpeed = min(rawSpeed, 30.0)
            let scale = rawSpeed > 1e-6 ? clampedSpeed / rawSpeed : 0.0
            let instVx = (dx / sampleDt) * scale
            let instVz = (dz / sampleDt) * scale
            let velAlpha = entry.lastMoveAt == nil ? 1.0 : 0.4
            entry.vx += (instVx - entry.vx) * velAlpha
            entry.vz += (instVz - entry.vz) * velAlpha
            entry.speed = hypot(entry.vx, entry.vz)

            let catchupDist = hypot(x - cur.x, z - cur.z)
            let baseDuration = clampedInterval * 1.25
            let catchupDuration = entry.speed > 1.0 ? catchupDist / entry.speed : baseDuration
            entry.prevX = cur.x
            entry.prevZ = cur.z
            entry.targetX = x
            entry.targetZ = z
            entry.segmentStart = now
            entry.duration = min(max(catchupDuration, baseDuration), clampedInterval * 3.0)
            entry.moveAngle = RaidMath.wrapAngle(RaidMath.facing(dx: dx, dz: dz) - facing)
            entry.lastMoveAt = now
        }
        entry.lastIngestAt = now
        entries[id] = entry
    }

    func sample(
        id: String,
        fallbackX: Double,
        fallbackZ: Double,
        animState: RaidAnimState,
        isFallen: Bool,
        now: TimeInterval,
        tickInterval: TimeInterval,
        interpolate: Bool,
        referenceSpeed: Double = RaidCharacterAnimator.referenceWalkSpeed
    ) -> RaidSmoothedMotion {
        guard let entry = entries[id] else {
            return RaidSmoothedMotion(x: fallbackX, z: fallbackZ, speed: 0, moveAngle: 0, isMoving: false)
        }
        let allowExtrapolate = interpolate && !isFallen && animState == .walk
        let pos = interpolate
            ? interpolatedPosition(entry: entry, now: now, extrapolate: allowExtrapolate, tickInterval: tickInterval)
            : (x: entry.targetX, z: entry.targetZ)
        if isFallen {
            return RaidSmoothedMotion(x: pos.x, z: pos.z, speed: 0, moveAngle: 0, isMoving: false)
        }
        if !interpolate {
            let moving = entry.speed > 0.5
            return RaidSmoothedMotion(
                x: pos.x,
                z: pos.z,
                speed: moving ? entry.speed : 0,
                moveAngle: entry.moveAngle,
                isMoving: moving
            )
        }
        let hold = max(tickInterval * 4.0, 0.18)
        let withinHold = entry.lastMoveAt.map { (now - $0) <= hold } ?? false
        if withinHold && entry.speed > 0.5 {
            return RaidSmoothedMotion(
                x: pos.x,
                z: pos.z,
                speed: entry.speed,
                moveAngle: entry.moveAngle,
                isMoving: true
            )
        }
        if animState == .walk {
            return RaidSmoothedMotion(
                x: pos.x,
                z: pos.z,
                speed: referenceSpeed,
                moveAngle: entry.moveAngle,
                isMoving: true
            )
        }
        return RaidSmoothedMotion(x: pos.x, z: pos.z, speed: 0, moveAngle: entry.moveAngle, isMoving: false)
    }

    private func interpolatedPosition(
        entry: Entry,
        now: TimeInterval,
        extrapolate: Bool,
        tickInterval: TimeInterval
    ) -> (x: Double, z: Double) {
        guard entry.duration > 1e-6 else { return (entry.targetX, entry.targetZ) }
        let elapsed = now - entry.segmentStart
        if elapsed <= entry.duration {
            let t = min(max(elapsed / entry.duration, 0), 1)
            return (
                entry.prevX + (entry.targetX - entry.prevX) * t,
                entry.prevZ + (entry.targetZ - entry.prevZ) * t
            )
        }
        guard extrapolate, entry.speed > 0.5 else {
            return (entry.targetX, entry.targetZ)
        }
        // Bounded dead-reckoning across brief tick arrival jitter so remote actors do not stall.
        let maxExtra = max(tickInterval * 3.0, 0.15)
        let extra = min(elapsed - entry.duration, maxExtra)
        let easedExtra = maxExtra * (1.0 - exp(-extra / (maxExtra * 0.6)))
        return (
            entry.targetX + entry.vx * easedExtra,
            entry.targetZ + entry.vz * easedExtra
        )
    }
}

/// Client-side movement predictor for the local player in live mode.
/// Advances smoothly at render rate while input is held, applies the same map/solid collision
/// as the server, and reconciles gently against authoritative server ticks without stalling
/// across network jitter or rubberbanding on stop.
final class RaidLocalMovePredictor {
    /// Current stop / moving-lead tolerance (ft), derived from the server's movement speed.
    /// While stopped, a server position within this distance never moves the character.
    private var tolerance: Double = RaidMath.predictionTolerance(speed: RaidMath.walkSpeed, tickHz: RaidMath.defaultTickHz)
    /// Beyond the tolerance, a settled divergence must persist this many distinct server ticks
    /// before the stopped player is eased toward the server.
    static let stopDivergenceTicks: Int = 5
    /// Consecutive distinct server ticks with zero server movement required before treating the server as blocked.
    static let blockedTickThreshold: Int = 10

    private(set) var isInitialized = false
    private(set) var x: Double = 0
    private(set) var z: Double = 0
    private var serverX: Double = 0
    private var serverZ: Double = 0
    private var lastServerMoveAt: TimeInterval = 0
    private var lastServerIngestAt: TimeInterval = 0
    private var lastServerTick: Int?
    private var unchangedServerTicks: Int = 0
    private var wasMoving = false
    /// Distinct server ticks in a row, while stopped, where the server position was farther than the tolerance.
    private var stoppedDivergentTicks = 0
    private(set) var currentMotion = RaidSmoothedMotion(x: 0, z: 0, speed: 0, moveAngle: 0, isMoving: false)

    func reset() {
        isInitialized = false
        wasMoving = false
        lastServerMoveAt = 0
        lastServerIngestAt = 0
        lastServerTick = nil
        unchangedServerTicks = 0
        stoppedDivergentTicks = 0
        tolerance = RaidMath.predictionTolerance(speed: RaidMath.walkSpeed, tickHz: RaidMath.defaultTickHz)
        currentMotion = RaidSmoothedMotion(x: 0, z: 0, speed: 0, moveAngle: 0, isMoving: false)
    }

    func ingestServer(x serverX: Double, z serverZ: Double, movementLocked: Bool, now: TimeInterval, tick: Int? = nil) {
        if !isInitialized {
            self.x = serverX
            self.z = serverZ
            self.serverX = serverX
            self.serverZ = serverZ
            self.lastServerMoveAt = now
            self.lastServerIngestAt = now
            self.lastServerTick = tick
            self.unchangedServerTicks = 0
            self.isInitialized = true
            self.currentMotion = RaidSmoothedMotion(x: serverX, z: serverZ, speed: 0, moveAngle: 0, isMoving: false)
            return
        }
        // Ignore duplicate UI redraws of the same server tick so stale snapshots never
        // poison lastServerIngestAt or trigger false server-blocked stalls.
        if let tick, tick == lastServerTick, !movementLocked {
            return
        }
        let moved = hypot(serverX - self.serverX, serverZ - self.serverZ)
        lastServerTick = tick
        lastServerIngestAt = now
        if !wasMoving {
            if hypot(serverX - x, serverZ - z) > tolerance {
                stoppedDivergentTicks += 1
            } else {
                stoppedDivergentTicks = 0
            }
        }
        if moved > 1e-4 {
            lastServerMoveAt = now
            unchangedServerTicks = 0
        } else {
            unchangedServerTicks += 1
        }
        self.serverX = serverX
        self.serverZ = serverZ
        if movementLocked || hypot(serverX - x, serverZ - z) >= 20.0 {
            x = serverX
            z = serverZ
            unchangedServerTicks = 0
            currentMotion.x = x
            currentMotion.z = z
        }
    }

    func step(
        dt: Double,
        moveX: Double,
        moveZ: Double,
        facing: Double,
        movementLocked: Bool,
        world: RaidWorld,
        now: TimeInterval
    ) -> RaidSmoothedMotion {
        let player = world.selfPlayer
        if !isInitialized {
            if let player {
                ingestServer(x: player.x, z: player.z, movementLocked: movementLocked, now: now)
            } else {
                return currentMotion
            }
        }
        guard !movementLocked, let player else {
            x = serverX
            z = serverZ
            wasMoving = false
            currentMotion = RaidSmoothedMotion(x: x, z: z, speed: 0, moveAngle: 0, isMoving: false)
            return currentMotion
        }
        let clampedDt = min(max(dt, 0), 0.1)
        tolerance = world.predictionTolerance
        let mag = hypot(moveX, moveZ)
        if mag > 0.05 {
            if !wasMoving {
                unchangedServerTicks = 0
                stoppedDivergentTicks = 0
            }
            wasMoving = true
            let stepX = moveX * world.walkSpeed * clampedDt
            let stepZ = moveZ * world.walkSpeed * clampedDt
            var boxes: [(x: Double, z: Double, halfExtent: Double)] = []
            var circles: [(x: Double, z: Double, radius: Double)] = []
            for entity in world.entities where entity.id != player.id {
                if entity.isSolidBox {
                    boxes.append((entity.x, entity.z, entity.radius))
                } else if entity.isSolidCharacter {
                    circles.append((entity.x, entity.z, entity.radius))
                }
            }
            let next = RaidMath.resolveMovement(
                x: x, z: z, dx: stepX, dz: stepZ,
                radius: player.radius,
                boxes: boxes, circles: circles,
                length: world.map.length, width: world.map.width
            )
            let movedX = next.x - x
            let movedZ = next.z - z
            x = next.x
            z = next.z
            let actualSpeed = clampedDt > 1e-5 ? hypot(movedX, movedZ) / clampedDt : world.walkSpeed * mag

            // Reconcile gently against authoritative server position while allowing normal RTT lead.
            let dirX = moveX / mag
            let dirZ = moveZ / mag
            let errX = x - serverX
            let errZ = z - serverZ
            let along = errX * dirX + errZ * dirZ
            let perpX = errX - along * dirX
            let perpZ = errZ - along * dirZ
            if clampedDt > 0 {
                let alphaPerp = 1.0 - exp(-clampedDt / 0.12)
                x -= perpX * alphaPerp
                z -= perpZ * alphaPerp

                let receivingTicks = (now - lastServerIngestAt) < 0.35
                let serverBlocked = receivingTicks && unchangedServerTicks >= Self.blockedTickThreshold
                let maxLead = serverBlocked ? 0.0 : tolerance
                if along > maxLead {
                    let excess = along - maxLead
                    let alphaAlong = 1.0 - exp(-clampedDt / 0.12)
                    x -= dirX * excess * alphaAlong
                    z -= dirZ * excess * alphaAlong
                } else if along < -0.5 {
                    let alphaCatch = 1.0 - exp(-clampedDt / 0.10)
                    x -= dirX * along * alphaCatch
                    z -= dirZ * along * alphaCatch
                }
            }
            x = RaidMath.clamp(x, min: player.radius, max: world.map.length - player.radius)
            z = RaidMath.clamp(z, min: player.radius, max: world.map.width - player.radius)

            let moving = actualSpeed > 0.5
            let moveAngle = RaidMath.wrapAngle(RaidMath.facing(dx: moveX, dz: moveZ) - facing)
            let reportedSpeed = moving ? min(max(actualSpeed, 0), world.walkSpeed) : 0
            currentMotion = RaidSmoothedMotion(
                x: x,
                z: z,
                speed: reportedSpeed,
                moveAngle: moveAngle,
                isMoving: moving
            )
            return currentMotion
        }

        if wasMoving {
            wasMoving = false
            // Judge divergence only from server ticks that arrive after the stop.
            stoppedDivergentTicks = 0
        }
        let distToServer = hypot(serverX - x, serverZ - z)
        // Once stopped, hold the local stop position indefinitely while the server settles within
        // tolerance, so stopping never slides the character back. Only a divergence beyond the
        // tolerance that persists across several server ticks (and is not a teleport, which snaps
        // in ingestServer) eases the player toward the server, and only down to the tolerance edge.
        if distToServer > tolerance,
           stoppedDivergentTicks >= Self.stopDivergenceTicks,
           unchangedServerTicks >= 2,
           clampedDt > 0 {
            let excess = distToServer - tolerance
            let alpha = 1.0 - exp(-clampedDt / 0.35)
            let pull = excess * alpha
            x += ((serverX - x) / distToServer) * pull
            z += ((serverZ - z) / distToServer) * pull
        }
        currentMotion = RaidSmoothedMotion(x: x, z: z, speed: 0, moveAngle: 0, isMoving: false)
        return currentMotion
    }
}
