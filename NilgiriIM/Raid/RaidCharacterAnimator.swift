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
    /// Reference walk speed (ft/s) that plays the Walk clip at its authored rate.
    static let referenceWalkSpeed = RaidMath.walkSpeed

    private(set) var current: RaidClip = .idle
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

        // Detect events from state edges.
        let enteredAttack = observation.animState == .attack && lastAnimState != .attack
        let enteredCast = observation.animState == .cast && lastAnimState != .cast
        let damaged: Bool
        if let hp = observation.hp, let last = lastHp {
            damaged = hp < last - 1e-6
        } else {
            damaged = false
        }
        let firstUpdate = lastAnimState == nil
        lastAnimState = observation.animState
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
                if enteredAttack {
                    startOneShot(pick(RaidClip.meleeVariants))
                } else if enteredCast {
                    startOneShot(.spellCast)
                }
                // A hit interrupts swings only if it is not the killing blow (handled above).
                if damaged {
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
                    currentRate = min(max(observation.speed / Self.referenceWalkSpeed, 0.5), 2.0)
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
        currentRate = 1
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
