import Combine
import Foundation
import SwiftUI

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

/// Death banner timing for the raid overlay only. Chat keeps its own timing.
/// During a deferred exit after death the banner stays fully visible, and
/// awards keep waiting, until the raid view closes.
@MainActor
final class RaidDeathBannerController: ObservableObject {
    @Published private(set) var shown = false
    @Published private(set) var opacity = 0.0
    private var task: Task<Void, Never>?
    private(set) var held = false

    func play(awards: AwardStackController, hold: Bool) {
        if hold {
            self.hold(awards: awards)
            return
        }
        task?.cancel()
        held = false
        awards.beginDeath()
        shown = true
        withAnimation(.none) { opacity = 1 }
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard Task.isCancelled == false, let self else { return }
            withAnimation(.easeOut(duration: 0.8)) { self.opacity = 0 }
            try? await Task.sleep(for: .milliseconds(800))
            guard Task.isCancelled == false else { return }
            self.shown = false
            awards.endDeath()
        }
    }

    /// Stops any pending fade and restores full opacity.
    func hold(awards: AwardStackController) {
        task?.cancel()
        task = nil
        held = true
        awards.beginDeath()
        shown = true
        withAnimation(.none) { opacity = 1 }
    }

    /// The raid left the death hold without closing, e.g. by switching to the sandbox.
    func release(awards: AwardStackController) {
        guard held else { return }
        held = false
        cancel()
        shown = false
        opacity = 0
        awards.endDeath()
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
