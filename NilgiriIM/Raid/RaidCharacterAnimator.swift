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
                moveAngle: 0,
                lastIngestAt: now
            )
            return
        }

        let dx = x - entry.targetX
        let dz = z - entry.targetZ
        let dist = hypot(dx, dz)

        if dist >= 20 {
            // Teleport or respawn: snap immediately without velocity spike.
            entry.prevX = x
            entry.prevZ = z
            entry.targetX = x
            entry.targetZ = z
            entry.segmentStart = now
            entry.duration = clampedInterval
            entry.lastMoveAt = nil
            entry.speed = 0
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

        // Live mode: only start a new interpolation segment when the authoritative server position changes.
        if dist > 1e-4 {
            let cur = interpolatedPosition(entry: entry, now: now)
            let sampleDt: TimeInterval
            if let lastMove = entry.lastMoveAt {
                sampleDt = min(max(now - lastMove, clampedInterval * 0.5), 0.25)
            } else {
                sampleDt = clampedInterval
            }
            entry.prevX = cur.x
            entry.prevZ = cur.z
            entry.targetX = x
            entry.targetZ = z
            entry.segmentStart = now
            // Slight buffer (> 1 tick) absorbs network arrival jitter without stalling between 25 Hz ticks.
            entry.duration = clampedInterval * 1.25
            entry.speed = dist / sampleDt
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
        interpolate: Bool
    ) -> RaidSmoothedMotion {
        guard let entry = entries[id] else {
            return RaidSmoothedMotion(x: fallbackX, z: fallbackZ, speed: 0, moveAngle: 0, isMoving: false)
        }
        let pos = interpolate ? interpolatedPosition(entry: entry, now: now) : (x: entry.targetX, z: entry.targetZ)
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
        let hold = max(tickInterval * 2.5, 0.12)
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
                speed: RaidCharacterAnimator.referenceWalkSpeed,
                moveAngle: entry.moveAngle,
                isMoving: true
            )
        }
        return RaidSmoothedMotion(x: pos.x, z: pos.z, speed: 0, moveAngle: entry.moveAngle, isMoving: false)
    }

    private func interpolatedPosition(entry: Entry, now: TimeInterval) -> (x: Double, z: Double) {
        guard entry.duration > 1e-6 else { return (entry.targetX, entry.targetZ) }
        let t = min(max((now - entry.segmentStart) / entry.duration, 0), 1)
        return (
            entry.prevX + (entry.targetX - entry.prevX) * t,
            entry.prevZ + (entry.targetZ - entry.prevZ) * t
        )
    }
}
