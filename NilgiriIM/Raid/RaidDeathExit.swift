import Foundation

/// Keeps the 3D raid on screen after the local player dies, so the death
/// animation can finish and the red `YOU ARE DEAD!` banner can be seen
/// before the view returns to chat.
///
/// The raid service ends a dead player's raid right away: a lone death (or the
/// last living player dying) ends it with `wipe`, and a death while others
/// still live removes the player and ends it with `left`. The MUD's death
/// text is not relayed to the raid socket after that, so the client detects
/// the death itself and shows the banner.
enum RaidDeathExit {
    /// Seconds the raid stays visible after the death animation finishes.
    static let holdAfterAnimation: TimeInterval = 1.0
    /// Used when the death clip's length is not known yet.
    static let fallbackClipDuration: TimeInterval = 2.5
    /// Longest the raid may stay up after the death, so a broken clip cannot trap the player.
    static let maximumDelay: TimeInterval = 6.0

    /// Delay from the death until the raid view closes: the rest of the death
    /// clip plus `holdAfterAnimation`, capped at `maximumDelay`.
    /// `clipDuration` is the loaded clip's length (nil or <= 0 when unknown);
    /// `elapsed` is how far into the clip the animation already is.
    static func delay(clipDuration: TimeInterval?, elapsed: TimeInterval = 0) -> TimeInterval {
        let duration: TimeInterval
        if let clipDuration, clipDuration.isFinite, clipDuration > 0 {
            duration = clipDuration
        } else {
            duration = fallbackClipDuration
        }
        let played = elapsed.isFinite ? min(max(elapsed, 0), duration) : 0
        let remaining = duration - played
        return min(maximumDelay, remaining + holdAfterAnimation)
    }

    /// True for the local player's own death sentences.
    static func isLocalDeathLine(_ line: String) -> Bool {
        HMVPrompt.announcesDeath(line)
    }
}

/// What the local character's death animation is doing right now, read from
/// the loaded clip. Nil when the local model is not playing a death clip.
struct RaidDeathClipProgress: Equatable {
    var duration: TimeInterval
    var elapsed: TimeInterval
}
