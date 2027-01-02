import Foundation
import Combine
import UIKit
import UserNotifications

/// One batch of experience and level overlays, in transcript order.
/// `messages` are already the on-screen words (`+87 XP!`, `LEVEL!`).
struct ProgressPulse: Equatable {
    struct Event: Equatable {
        let id: Int
        let messages: [String]
    }

    let id: Int
    let messages: [String]
    /// Recent batches, oldest first. SwiftUI may coalesce several changes into
    /// one update, so views read every batch newer than the last one they showed.
    private(set) var history: [Event] = []

    static let historyLimit = 32

    static func appending(id: Int, messages: [String], to previous: ProgressPulse?) -> ProgressPulse {
        var pulse = ProgressPulse(id: id, messages: messages)
        let earlier = previous?.history ?? []
        pulse.history = Array((earlier + [Event(id: id, messages: messages)]).suffix(historyLimit))
        return pulse
    }

    func messagesToShow(after seen: Int) -> [String] {
        guard id > seen else { return [] }
        if history.isEmpty { return messages }
        return history.filter { $0.id > seen }.flatMap(\.messages)
    }
}

/// The App Store listing is newer than this build. Nil hides the alert.
/// `pageURL` is always https.
struct AppStoreUpdateNotice: Equatable {
    let version: String
    let pageURL: URL
}

/// Wakes one poll sleep when the event stream attaches or drops.
/// `wake` can run on any thread and is safe to call more than once.
private final class PollSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false

    func wake() {
        let pending: CheckedContinuation<Void, Never>?
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }

    func wait(nanoseconds: UInt64) async {
        let sleepTask = Task { [self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            self.wake()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.lock.lock()
                if self.finished {
                    self.lock.unlock()
                    continuation.resume()
                    return
                }
                self.continuation = continuation
                self.lock.unlock()
            }
        } onCancel: {
            sleepTask.cancel()
            self.wake()
        }
        sleepTask.cancel()
    }
}

@MainActor
final class IMSession: ObservableObject {
    /// Always the public IM host. A URL saved by an older build is removed and never read.
    let serverURL = "https://nilgiri.net/im"
    /// Host this client uses for the IM server. Raid handoff rewrites a
    /// localhost `ws_url` onto this host when the phone is not on loopback.
    var imServerHost: String {
        URL(string: serverURL)?.host ?? "nilgiri.net"
    }
    /// Live `NILGIRI-RAID` handoff waiting for the play screen to open 3D raid mode.
    @Published private(set) var pendingRaidHandoff: RaidHandoffPayload?
    @Published var name = ""
    @Published var password = ""
    @Published var token: String?
    @Published var sessionId: String?
    @Published var character: String?
    /// Last HMV prompt that is still current. A newer prompt replaces it outright.
    /// A saved or catch-up DEAD is not current across login, resume, or leaving
    /// the welcome menu; a live line has to say dead again.
    /// A negative count and a downed condition live here, not in the line text.
    @Published private(set) var vitals: HMVPrompt.Vitals?
    /// Bumps when a line that just arrived says the character died.
    /// Replacing a saved transcript does not bump it.
    @Published private(set) var deathBannerID = 0
    /// Awards from lines that just arrived (`+87 XP!`, `LEVEL!`), in order.
    /// Replacing a saved transcript does not set it. The line text stays.
    @Published private(set) var progressPulse: ProgressPulse?
    /// Latest long-exit listing. Nil until one has been read, including after
    /// the transcript is wiped. Reading it does not change line text.
    @Published private(set) var roomExits: RoomExitListing?
    @Published var lines: [LineDTO] = []
    /// SGR at the start of each visible line. Prompt-only lines that are not
    /// shown still move `colourCarry`, so a reset on a dropped prompt is the
    /// next row's start. The line text is not rewritten.
    private(set) var colourStarts: [String: Ansi.State] = [:]
    /// SGR after the last raw line walked, including lines that were not shown.
    private var colourCarry = Ansi.State.initial
    /// Word hilited in the main transcript. Nil when nothing is hilited.
    /// Later actions can target this. The server's line text is not changed.
    @Published private(set) var hilitedWord: String?
    @Published var status = "Parked on the IM server when this app is in the background."
    /// Set for one login, resume, reconnect, or creation attempt. Nil hides the alert.
    @Published var outageAlert: OutageKind?
    /// Server sentence when this build's version differs. Nil hides the alert.
    /// Set once from a successful login. OK clears it. Login does not wait on it.
    @Published var updateMessage: String?
    /// App Store listing is newer than this build. Nil hides the alert.
    /// Checked at launch and on return to the foreground, at most once a day
    /// after a lookup that actually returned a version. Login does not wait on it.
    @Published var appStoreUpdate: AppStoreUpdateNotice?
    /// After the first alert, since polling stays quiet until a new attempt or a success.
    private var outageLatched = false
    /// The player closed an update alert this launch. Another one is not stacked on it.
    private var updateNoticeDismissed = false
    /// An update alert has already been on screen this launch.
    /// The other source does not follow it, including after this one is cleared.
    private var updateNoticePresented = false
    /// Store listing waiting for the outage alert to leave. Not on screen yet.
    private var pendingAppStore: AppStoreUpdateNotice?
    /// Server sentence waiting for the outage alert to leave.
    private var pendingServerMessage: String?
    /// Lookup in flight. Launch and foreground share this so the requests do not overlap.
    private var appStoreLookupInFlight = false
    /// The outage path hid this alert. The binding's dismiss is not the player's OK,
    /// including when that dismiss arrives after the notice is shown again.
    private var suppressAppStoreDismiss = false
    private var suppressServerUpdateDismiss = false
    /// https page from the listing that raised the alert. Kept after OK so Update
    /// can still open it if the alert clears the notice first.
    private var appStoreUpdatePage: URL?
    /// Retry dismisses the alert before the new attempt finishes. That dismiss must
    /// not clear an alert the attempt just raised.
    private var suppressOutageDismiss = false
    /// What Retry repeats. Login and resume stay on the parked session.
    /// Creation retries the form, the last answer, or the abort DELETE.
    private enum OutageFollowUp {
        case login
        case create
        case answer(String)
        case delete(String)
    }
    private var outageFollowUp: OutageFollowUp = .login
    @Published var parked = false
    @Published var busy = false
    @Published var command = ""
    /// True while the welcome menu is up. Login, creation, since, and the
    /// stream's `: {"menu":true|false}` comments all write this. The panel
    /// sends 0 or 1; the server answers PRESS RETURN itself.
    /// Delete character sends 3 from its own dialog, then the two passwords.
    @Published private(set) var atMenu = false
    /// The scrollback is on screen and the MUD is not attached. Set when since
    /// reports `connected: false` or a closed restored session (`closed` and
    /// `resumed`), when the stream emits `disconnected`, or when input is
    /// refused with `not_connected`. Cleared on a successful login or a live
    /// since/stream. The transcript bytes are not touched.
    @Published private(set) var isDetached = false
    /// True while a re-login of a detached session is in flight.
    @Published private(set) var reconnecting = false
    /// Why the reconnect banner is up. A wizlock `message`, or a short local
    /// sentence. Never copied into the transcript.
    @Published private(set) var detachReason: String?
    /// False while `isDetached` is set. Logged out is not this state.
    var isConnected: Bool { isDetached == false }
    /// Banner copy. The wizlock sentence stays as the server sent it (ANSI
    /// stripped for the chrome only). "Reconnecting…" is added while a try runs.
    var reconnectBannerText: String {
        let reason = detachReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if reconnecting {
            if reason.isEmpty || reason == "Disconnected from the game." {
                return "Reconnecting…"
            }
            return reason + "\nReconnecting…"
        }
        if reason.isEmpty {
            return "Disconnected from the game."
        }
        return reason
    }
    /// A menu choice is in flight. The panel ignores a second tap.
    @Published private(set) var menuBusy = false
    /// Quit, or parking on the menu, is leaving for good.
    /// A close that arrives after the menu flag drops must not log in again.
    private var menuExit = false
    /// Delete-character dialog is up, or choice 3 is in flight.
    /// The panel stays so the command line does not replace it when the
    /// server drops the menu flag for the password prompts.
    @Published private(set) var characterDeleteActive = false
    /// Choice `3` was sent. Cancel can answer a leftover password prompt.
    private var characterDeleteSent = false
    /// The success sentence has been seen. A later close unlinks this character.
    private var characterDeleted = false
    /// Unlink for a successful delete has started.
    private var characterDeleteSettled = false
    /// Set when login failed because this name is not a character yet.
    @Published var characterMissing = false
    /// Name/email form, then the creation wizard. The account is not written
    /// until the server returns a login body. An open creation id and a
    /// snapshot are stored so backgrounding or a relaunch can resume the draft.
    @Published var creating = false
    @Published var createName = ""
    @Published var createEmail = ""
    @Published var createError: String?
    /// ANSI greeting for the creation wizard. Shown as sent, not as a transcript line.
    @Published var createGreeting: String?
    @Published var createStep: CreateStep?
    /// Bumped for every decoded step so the wizard resets its fields, including a reroll.
    @Published private(set) var createStepSerial = 0
    /// One section per server step whose info was copied, in arrival order.
    /// Password-step info is included. The password itself is never in that text.
    /// The line strings are unchanged. Rules between sections are view chrome.
    @Published var createLog: [CreateLogSection] = []
    @Published var createBusy = false
    /// Open creation. Also stored under the UserDefaults key `createCID` so the
    /// next launch can drop a draft the app did not get to cancel.
    private var createCID: String?
    /// The password just submitted. Stored only after the login body arrives.
    private var createPassword: String?
    /// Bumped on cancel and on an ended creation so a late response is ignored.
    private var createGeneration = 0
    /// Info lines of the last step copied into `createLog`. An error re-send
    /// of that same block is not copied again.
    private var createLogBlock: [String]?
    @Published private(set) var savedName = ""
    /// True after the app writes `name` (restore, or the name taken after creation)
    /// until the user edits Name to something else. LoginView must not clear Password
    /// for the app's write.
    private(set) var suppressNameClear = false
    /// `name` stored with `suppressNameClear`.
    private var nameAssignedByApp: String?
    @Published private(set) var savedTokenAvailable = false
    /// Characters this device still has a bearer for. The on-screen name is first.
    @Published private(set) var rosterNames: [String] = []
    /// Canonical spelling learned from `You login|reconnect <Name> into the game.`
    /// Keyed by the lowercased character name. Login's `character` is not stored
    /// here, so an echo that differs only by case does not replace a learned name.
    @Published private(set) var displayNames: [String: String] = [:]
    /// Name-bar list. Locked after Unlink when more than one character remains.
    @Published var characterPickerPresented = false
    @Published var characterPickerLocked = false
    /// Login cover for another character. The character on screen stays connected.
    @Published var addingCharacter = false
    /// Unlink closed the on-screen character and more than one is still logged in.
    @Published private(set) var choosingCharacter = false
    /// From `GET /characters`, when that request has answered.
    @Published private(set) var reportedDeviceCount: Int?
    @Published private(set) var reportedDeviceLimit = 6
    /// Set before the resume or catch-up lines are published, and cleared only
    /// after the transcript finishes easing. While this is true the view must not
    /// snap to the bottom.
    @Published private(set) var pendingResumeReveal = false
    /// Id of the separator the transcript should park on before easing to the bottom.
    @Published private(set) var resumeSeparatorID: String?

    private var lastSeq: Int64 = 0
    private var pollTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    /// True while `stream()` is inside an open event-stream body.
    /// Polling uses the short interval until this is set, then a slow heartbeat.
    private var streamAttached = false
    /// Bumped each time `streamAttached` flips, so a sleep can tell a drop from a timeout.
    private var streamGeneration = 0
    private var pollSleeper: PollSleeper?
    /// `/since` while the event stream is down. This is the only catch-up if the stream never opens.
    private static let livePollNanoseconds: UInt64 = 2_000_000_000
    /// Badge clear and closed-session check while the event stream is healthy.
    private static let liveHeartbeatNanoseconds: UInt64 = 30_000_000_000
    /// Scrollback cap. Past this, oldest server lines drop in one chunk.
    private static let transcriptCap = 4000
    /// Where a chunk trim stops, so the next few hundred appends keep the same first row.
    private static let transcriptTrimFloor = 3500
    private var didRestore = false
    private var didAutoLogin = false
    /// One re-login at a time. A poll tick during that attempt does not post another.
    private var reconnectInFlight = false
    /// After a failed re-login the poll waits until this instant. A tap, coming
    /// back to the app, and switching character do not.
    private var reconnectNotBefore = Date.distantPast
    private var reconnectAttempt = 0
    /// Bumped when the on-screen character changes so a login started for
    /// someone else cannot paint over whoever is up now.
    private var screenGeneration = 0
    private var desiredParked = false
    private var parkApplying = false
    private var lastParkOK = true
    private var pendingUnpark = false
    private var parkWaiters: [CheckedContinuation<Void, Never>] = []
    /// Prompt parsed from the batch currently being applied. Committed once.
    private var pendingVitals: HMVPrompt.Vitals?
    /// When the death overlay last started, so a prompt and the death sentence
    /// in the same breath do not start it twice.
    private var deathBannerAt: Date?
    /// This live batch included a death sentence or a prompt that says dead.
    /// Cleared on commit. The overlay runs only when the batch still ends dead,
    /// so a later prompt in the same catch-up does not flash.
    private var liveDeathInBatch = false
    /// Login, resume, or creation is applying its backlog. A stream line in
    /// this window can still confirm death. The backlog itself cannot.
    /// Depth covers a poll that overlaps that attempt.
    private var reentryDepth = 0
    /// A live prompt or death sentence adopted DEAD during re-entry.
    private var reentrySawLiveDeath = false
    /// Bumps when a live line adopts DEAD. The welcome menu records the value
    /// as it is shown, so leaving the menu can tell a new death from an old one.
    private var liveDeathEpoch = 0
    /// `liveDeathEpoch` when the welcome menu was entered.
    private var menuDeathEpoch = 0
    /// False until the first login or since body in this process is applied.
    /// Death inside that first backlog is history, same as a replaced buffer.
    private var didApplyEntryBacklog = false
    /// Seq of the line that last changed the header. Catch-up can hand the
    /// death lines over again after `<2h 100m 94v>` has already arrived.
    /// An older seq must not put those counts, or DEAD, back.
    /// Seqs belong to one session. Another character's seq must not stay here.
    private var headerSeq: Int64 = 0
    /// Bumped in `stopLive`. A since or stream that started earlier belongs to
    /// the character who was on screen then. Applying it after a switch writes
    /// that character's prompt onto the new one, and their higher seq blocks
    /// every later prompt.
    private var liveEpoch = 0
    /// `+87 XP!` / `LEVEL!` collected from this live batch. Cleared on commit.
    private var liveProgress: [String] = []
    private var progressSerial = 0
    /// Long-exit lines seen so far. A block can span server lines, so this
    /// stays across appends. A replaced transcript starts it over.
    private var exitScan = RoomExitScan()
    private let defaults = UserDefaults.standard
    /// In-memory transcript and secrets for characters that are not on screen.
    private var held: [String: HeldCharacter] = [:]
    /// Unfinished `You login|reconnect ...` text from a partial server line.
    /// Recognition only. The transcript lines are not joined or rewritten.
    private var canonicalCarry = ""
    /// Lowercased character the carry belongs to. A different character drops it.
    private var canonicalCarryOwner = ""
    /// A character this phone just created, whose `/device` has not succeeded.
    /// A device-limit 409 menu-parks only that session.
    private var createdUnbound = false

    private enum StoreKey {
        static let name = "im.name"
        static let character = "im.character"
        static let lastSeq = "im.lastSeq"
        static let disconnectAt = "im.disconnectAt"
        static let disconnectSeq = "im.disconnectSeq"
        static let disconnectName = "im.disconnectName"
        /// Server `disconnectedAt` (epoch ms) saved for a gap that has no new line yet.
        static let disconnectServerMs = "im.disconnectServerMs"
        /// Last server instant already drawn, so a later poll of the same value does not
        /// add another separator.
        static let shownDisconnectMs = "im.shownDisconnectMs"
        /// "hp,mana,moves" or "hp,mana,moves,condition" for the character in `hmvName`.
        static let hmv = "im.hmv"
        static let hmvName = "im.hmvName"
        /// Draft id while creation is open. Cleared on finish and on cancel.
        static let createCID = "createCID"
        /// Wizard snapshot so a backgrounded or relaunched creation can resume.
        static let createSnapshot = "createSnapshot"
        /// Unix time of the last iTunes lookup that returned a version.
        static let appStoreCheckedAt = "im.appStoreCheckedAt"
    }

    private enum RosterKey {
        static let names = "im.roster"
        static let active = "im.activeCharacter"
        /// Canonical spellings, keyed by lowercased character name. Display only.
        static let displayNames = "im.displayNames"
    }

    /// One logged-in character. The live `IMSession` fields mirror whoever is on screen.
    private struct HeldCharacter {
        var name: String
        var password: String
        var token: String
        var sessionId: String
        var lines: [LineDTO]
        var lastSeq: Int64
        var vitals: HMVPrompt.Vitals?
        var headerSeq: Int64
        var atMenu: Bool
        var parked: Bool
        var roomExits: RoomExitListing?
        var exitScan: RoomExitScan
        var command: String
        var didApplyEntryBacklog: Bool
        var menuExit: Bool
        var liveDeathEpoch: Int
        var menuDeathEpoch: Int
        /// Scrollback kept, MUD not attached. The command bar stays down.
        var detached: Bool = false
        var detachReason: String? = nil
        /// SGR walk for `lines`, including prompt-only lines that were not stored.
        var colourCarry: Ansi.State = .initial
        var lineColourStarts: [String: Ansi.State] = [:]
    }

    private static let maxCharacters = 6
    private static let deviceFullMessage = "This device already has 6 characters."

    /// Per-character UserDefaults key. The base stays `im.lastSeq` and the
    /// character's lowercased name is the suffix, so two transcripts do not share a cursor.
    private func scopedKey(_ base: String, character owner: String? = nil) -> String {
        let name = (owner ?? character ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard name.isEmpty == false else { return base + ".unset" }
        return base + "." + name
    }

    private func characterKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private enum ResumeOutcome: Equatable {
        case ready
        case rejected
        case closed
        case offline
        /// Proxy or MUD outage. The stored token and session id stay.
        case outage(OutageKind)
        /// Since applied a session that is not attached (`connected` false, or
        /// `closed` with `resumed`). The transcript and the divider stay.
        /// The command bar does not. Reconnect opens the login screen.
        case detached
        /// The on-screen session changed while this request was in flight.
        /// Nothing was applied. The caller must not log the new character out.
        case superseded
    }

    private struct HTTPFailure: Error {
        let status: Int
        let message: String
        /// `message` from the JSON body, when the server sent one beside `error`.
        var serverMessage: String? = nil
    }

    /// `/input` was refused because the MUD is not attached. The banner already says so.
    private struct NotConnected: Error {}

    init() {
        defaults.removeObject(forKey: "im.serverURL")
        let storedName = defaults.string(forKey: StoreKey.name) ?? ""
        let storedCharacter = defaults.string(forKey: StoreKey.character) ?? ""
        let legacyToken = SessionSecrets.get(SessionSecrets.Account.token)
        let legacySession = SessionSecrets.get(SessionSecrets.Account.sessionId)
        let loggedIn = legacyToken != nil && legacySession != nil
        let migrationName = storedCharacter.isEmpty == false ? storedCharacter : storedName
        if loggedIn, migrationName.isEmpty == false {
            SessionSecrets.migrateSingleEntry(into: migrationName)
            CharacterPreferenceScope.migrateLoggedInCharacter(migrationName)
            if defaults.stringArray(forKey: RosterKey.names) == nil {
                defaults.set([migrationName], forKey: RosterKey.names)
                defaults.set(migrationName, forKey: RosterKey.active)
            }
        } else {
            if migrationName.isEmpty == false {
                SessionSecrets.migrateSingleEntry(into: migrationName)
            }
            CharacterPreferenceScope.migrateLoggedInCharacter(nil)
        }
        loadRoster()
        let activeName = resolvedActiveName(fallback: storedCharacter.isEmpty ? storedName : storedCharacter)
        if activeName.isEmpty == false {
            assignNameFromApp(activeName)
            savedName = activeName
            character = activeName
            CharacterPreferenceScope.adopt(activeName)
        } else if storedName.isEmpty == false {
            assignNameFromApp(storedName)
            savedName = storedName
        }
        let passwordOwner = character ?? (storedName.isEmpty ? nil : storedName)
        if let passwordOwner,
           let storedPassword = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.password, passwordOwner)) {
            password = storedPassword
        } else if let legacyPassword = SessionSecrets.get(SessionSecrets.Account.password) {
            password = legacyPassword
        }
        if let character, character.isEmpty == false {
            token = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.token, character))
            sessionId = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.sessionId, character))
            if let rawSeq = defaults.string(forKey: scopedKey(StoreKey.lastSeq)), let seq = Int64(rawSeq) {
                lastSeq = seq
            }
            restoreVitals()
        }
        if token == nil,
           let legacyToken = SessionSecrets.get(SessionSecrets.Account.token),
           let legacySession = SessionSecrets.get(SessionSecrets.Account.sessionId) {
            token = legacyToken
            sessionId = legacySession
        }
        savedTokenAvailable = token != nil && sessionId != nil
    }

    /// Restore and the name taken after creation. Login must not clear Password for this write.
    private func assignNameFromApp(_ value: String) {
        nameAssignedByApp = value
        suppressNameClear = true
        name = value
    }

    /// True when `newName` is the app's own write and Password must stay.
    /// A user edit to a different name returns false and drops the marker.
    func acknowledgeNameWrite(_ newName: String) -> Bool {
        guard suppressNameClear else { return false }
        if nameAssignedByApp == newName {
            return true
        }
        suppressNameClear = false
        nameAssignedByApp = nil
        return false
    }

    /// The transcript reports the hilited word, or nil when that hilite clears.
    func setHilitedWord(_ word: String?) {
        guard hilitedWord != word else { return }
        hilitedWord = word
    }

    /// True when the picker can offer another login. Six logged-in characters,
    /// or a server count already at the cap, hides the row entirely.
    var canAddCharacter: Bool {
        if rosterNames.count >= Self.maxCharacters { return false }
        if let reportedDeviceCount, reportedDeviceCount >= reportedDeviceLimit { return false }
        return true
    }

    func isCurrentCharacter(_ name: String) -> Bool {
        guard let character else { return false }
        return namesEqual(character, name)
    }

    /// Name bar and picker spelling. A canonical name learned from the game
    /// wins. Otherwise the saved name is shown as it was stored.
    /// Keys stay on the lowercased name either way.
    func displayedName(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return name }
        let key = characterKey(trimmed)
        if let known = displayNames[key], namesEqual(known, trimmed) {
            return known
        }
        return trimmed
    }

    /// Name bar text for the character on screen.
    var displayedCharacter: String? {
        guard let character, character.isEmpty == false else { return nil }
        return displayedName(for: character)
    }

    /// True when Enter should try the saved bearer token before posting a login.
    var offersResume: Bool {
        if addingCharacter { return false }
        guard savedTokenAvailable || (token != nil && sessionId != nil) else { return false }
        if savedName.isEmpty { return false }
        if namesEqual(name, savedName) { return true }
        if let character, namesEqual(name, character) { return true }
        return false
    }

    func restoreOnLaunch() async {
        // The scene phase does not emit the initial `.active`, so launch checks here.
        checkAppStoreVersionIfDue()
        guard didRestore == false else { return }
        didRestore = true
        if restorePersistedCreation() {
            // Init may have loaded a parked character's bearer. Leave that
            // Keychain pair in place, but keep it off screen so the wizard
            // is what RootView shows.
            token = nil
            sessionId = nil
            return
        }
        discardOrphanedCreation()
        guard token != nil, sessionId != nil else { return }
        busy = true
        status = "Resuming parked session…"
        defer { busy = false }
        outageLatched = false
        switch await resumeDirect() {
        case .ready:
            break
        case .offline:
            pendingUnpark = true
            status = "Could not reach the IM server. The parked session is still saved."
            startLive()
        case .outage(let kind):
            holdSessionThroughOutage(kind)
        case .closed:
            await handleClosedSession()
        case .detached:
            // since already inserted the divider and the latest scrollback.
            // Stay there. Reconnect opens the login screen; it does not enter the game.
            stopLive()
        case .rejected:
            _ = await handleRejectedSession(thenLogin: true)
        case .superseded:
            break
        }
        notePrefsSession()
    }

    func login() async {
        menuExit = false
        busy = true
        characterMissing = false
        defer { busy = false }
        outageLatched = false
        outageFollowUp = .login
        if offersResume {
            hydrateSavedSession()
            switch await resumeDirect() {
            case .ready:
                return
            case .offline:
                pendingUnpark = true
                status = "Could not reach the IM server. The parked session is still saved."
                startLive()
                notePrefsSession()
                return
            case .outage(let kind):
                holdSessionThroughOutage(kind)
                notePrefsSession()
                return
            case .closed:
                await handleClosedSession()
                return
            case .detached:
                await autoPasswordLogin(bypassBackoff: true)
                return
            case .rejected:
                if await handleRejectedSession(thenLogin: false) { return }
            case .superseded:
                return
            }
        }
        await passwordLogin()
    }

    /// OK on the outage alert. The token and session id stay so a later retry can resume.
    func acknowledgeOutage() {
        if suppressOutageDismiss {
            suppressOutageDismiss = false
            return
        }
        outageAlert = nil
        scheduleDeferredUpdateNotice()
    }

    /// OK on the server version notice. The session is already open. This does not log out.
    /// A later App Store alert is not stacked on top in the same launch.
    func acknowledgeUpdateMessage() {
        updateMessage = nil
        pendingAppStore = nil
        pendingServerMessage = nil
        updateNoticeDismissed = true
    }

    /// One notice per successful login. A missing or blank sentence hides the alert.
    /// Assigning this does not wait, and it does not refuse the session.
    /// The words are the server's, trimmed only. An App Store alert already
    /// shown or waiting, or one the player already closed, keeps this one off.
    private func noteUpdateMessage(_ message: String?) {
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            pendingServerMessage = nil
            updateMessage = nil
            return
        }
        if updateNoticeDismissed || appStoreUpdate != nil || pendingAppStore != nil {
            return
        }
        // The server alert is already up. A newer sentence replaces the text.
        if updateMessage != nil {
            updateMessage = trimmed
            return
        }
        if updateNoticePresented {
            return
        }
        if outageAlert != nil {
            pendingServerMessage = trimmed
            return
        }
        pendingServerMessage = nil
        updateMessage = trimmed
        updateNoticePresented = true
    }

    /// The outage alert is up, so an update alert must not sit on top of it.
    /// The same notice is shown again once the outage is gone, unless the player
    /// already closed an update alert this launch.
    private func stashUpdateNoticeForOutage() {
        if let notice = appStoreUpdate {
            pendingAppStore = notice
            suppressAppStoreDismiss = true
            appStoreUpdate = nil
            return
        }
        if let message = updateMessage, message.isEmpty == false {
            pendingServerMessage = message
            suppressServerUpdateDismiss = true
            updateMessage = nil
        }
    }

    /// The alert binding flipped to hidden. Hiding for an outage is not OK.
    func appStoreAlertDidDismiss() {
        if suppressAppStoreDismiss {
            suppressAppStoreDismiss = false
            return
        }
        guard appStoreUpdate != nil else { return }
        acknowledgeAppStoreUpdate()
    }

    /// The server-sentence alert binding flipped to hidden. Hiding for an outage is not OK.
    func updateMessageAlertDidDismiss() {
        if suppressServerUpdateDismiss {
            suppressServerUpdateDismiss = false
            return
        }
        guard updateMessage != nil else { return }
        acknowledgeUpdateMessage()
    }

    /// After the outage dialog finishes dismissing. Presenting in the same
    /// turn drops the next alert, so this waits briefly.
    private func scheduleDeferredUpdateNotice() {
        let waiting = pendingAppStore != nil || (pendingServerMessage?.isEmpty == false)
        guard waiting else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.flushDeferredUpdateNotice()
        }
    }

    private func flushDeferredUpdateNotice() {
        if updateNoticeDismissed {
            pendingAppStore = nil
            pendingServerMessage = nil
            return
        }
        guard outageAlert == nil else { return }
        guard appStoreUpdate == nil, updateMessage == nil else { return }
        if let notice = pendingAppStore {
            publishAppStoreUpdate(notice)
            return
        }
        if let message = pendingServerMessage, message.isEmpty == false {
            pendingServerMessage = nil
            updateMessage = message
            updateNoticePresented = true
        }
    }

    /// Retry repeats the request that failed. A stored bearer resumes.
    /// Create retries the form. A step retries the last answer. An abort retries DELETE.
    func retryOutage() async {
        suppressOutageDismiss = true
        let followUp = outageFollowUp
        outageAlert = nil
        outageLatched = false
        switch followUp {
        case .login:
            await login()
        case .create:
            await startCharacterCreation()
        case .answer(let value):
            await answerCharacterCreation(value)
        case .delete(let cid):
            await performDeleteCreation(cid)
        }
        // A dismiss of the alert Retry just closed can arrive after the new
        // attempt has raised another one. Leave the flag set so that dismiss
        // does not clear the new alert. If this attempt raised nothing, drop it.
        if outageAlert == nil {
            suppressOutageDismiss = false
        }
    }

    /// Opens the name and email form. The name is left blank; the saved character is not copied in.
    func openCharacterCreation() {
        createGeneration += 1
        setCreateCID(nil)
        createPassword = nil
        createGreeting = nil
        createStep = nil
        createError = nil
        createBusy = false
        resetCreateLog()
        createName = ""
        createEmail = ""
        characterMissing = false
        creating = true
        persistCreationSnapshot()
    }

    func startCharacterCreation() async {
        let trimmedName = createName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = createEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedName.isEmpty == false, trimmedEmail.isEmpty == false, createBusy == false else { return }
        let generation = createGeneration
        createBusy = true
        createError = nil
        defer { createBusy = false }
        do {
            let http = try await createSend(
                method: "POST",
                path: "/v1/create",
                json: [
                    "name": trimmedName,
                    "email": trimmedEmail,
                    "appVersion": Self.appVersion
                ]
            )
            guard generation == createGeneration else {
                abortLateCreation(http.data)
                return
            }
            if let message = OutageKind.creationFormMessage(status: http.status, data: http.data) {
                presentCreationInlineError(message, phase: .start)
                return
            }
            if let kind = OutageKind.http(status: http.status, data: http.data) {
                reportOutage(kind, retry: .create)
                return
            }
            await handleCreateHTTP(http, phase: .start, generation: generation)
        } catch {
            guard generation == createGeneration else { return }
            if let kind = OutageKind.transport(error) {
                reportOutage(kind, retry: .create)
                return
            }
            presentCreateFailure(failureMessage(error), phase: .start)
        }
    }

    func answerCharacterCreation(_ value: String) async {
        guard let cid = createCID, createBusy == false else { return }
        guard value.isEmpty == false else { return }
        if createStep?.isPassword == true {
            createPassword = value
        }
        let generation = createGeneration
        createBusy = true
        defer { createBusy = false }
        do {
            let http = try await createSend(
                method: "POST",
                path: "/v1/create/\(pathComponent(cid))/answer",
                json: ["value": value]
            )
            guard generation == createGeneration else {
                abortLateCreation(http.data)
                return
            }
            if let message = OutageKind.creationFormMessage(status: http.status, data: http.data) {
                presentCreationInlineError(message, phase: .answer)
                return
            }
            if let kind = OutageKind.http(status: http.status, data: http.data) {
                reportOutage(kind, retry: .answer(value))
                return
            }
            await handleCreateHTTP(http, phase: .answer, generation: generation)
        } catch {
            guard generation == createGeneration else { return }
            if let kind = OutageKind.transport(error) {
                reportOutage(kind, retry: .answer(value))
                return
            }
            presentCreateFailure(failureMessage(error), phase: .answer)
        }
    }

    /// Cancel, or the creation screen leaving while the app is in front.
    /// DELETE is fire-and-forget. Backgrounding does not call this: the
    /// open creation stays so the same step is there on return.
    func cancelCharacterCreation(becauseAppBackgrounded: Bool = false) {
        let cid = createCID
        createGeneration += 1
        clearCreationMemory()
        if becauseAppBackgrounded {
            status = "Character creation was cancelled because you left the app. No character was created. Tap Create new character to start again."
        } else {
            status = "Character creation cancelled. No character was created."
        }
        if let cid {
            deleteCreation(cid)
        }
    }

    /// Safety net when the wizard view goes away while a creation is still open.
    /// Backgrounding can drop the view without the player leaving creation, so
    /// that case keeps the draft.
    func abandonCharacterCreationIfNeeded() {
        guard createCID != nil else { return }
        if UIApplication.shared.applicationState == .background { return }
        cancelCharacterCreation()
    }

    /// Scene went to the background during creation. Keep the draft and write
    /// the snapshot so a later launch can put the same step back.
    func noteCreationBackgrounded() {
        guard creating else { return }
        persistCreationSnapshot()
    }

    /// Scene is active again. The in-memory wizard is still the one that was
    /// open. A process that was killed is restored from `restoreOnLaunch`.
    func noteCreationForegrounded() {
        guard creating else { return }
        persistCreationSnapshot()
    }

    /// Posts the command line. `fallback` is sent only when the field is blank,
    /// and it is not written into the field, so a repeated command can stay
    /// a grey placeholder. The welcome menu is the panel; a typed line would
    /// answer it. Semicolons are not special here: Say, hot buttons, and
    /// saved actions send their text whole. Command mode splits before it
    /// calls `sendLine`.
    func send(fallback: String? = nil) async {
        guard atMenu == false, characterDeleteActive == false, isDetached == false else { return }
        menuExit = false
        let typed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = typed.isEmpty
            ? (fallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            : typed
        guard text.isEmpty == false else { return }
        // Already blank when repeating a placeholder. Leaving `command` alone
        // avoids a field update that would restart the keyboard session.
        if command.isEmpty == false {
            command = ""
        }
        await sendLine(text)
    }

    /// One command on the input post `send()` uses. Does not read the field
    /// and does not split on `;`. Command mode calls this once per piece,
    /// after the field has already been cleared, so a later piece is not
    /// written into the line.
    func sendLine(_ text: String) async {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.isEmpty == false else { return }
        guard atMenu == false, characterDeleteActive == false, isDetached == false else { return }
        menuExit = false
        do {
            let data = try await postInput(line)
            noteMenuFlag(data)
        } catch is NotConnected {
            return
        } catch {
            status = failureMessage(error)
        }
    }

    /// Welcome-menu choice. `1` enters the game. `0` quits and unlinks.
    /// Change-password is the dialog, not choice `2`.
    /// Delete character is its own dialog, not this method.
    /// The server answers PRESS RETURN itself; this does not send a blank line.
    func chooseMenu(_ choice: String) async {
        guard atMenu, menuBusy == false, characterDeleteActive == false, isDetached == false else { return }
        guard choice == "0" || choice == "1" else { return }
        menuBusy = true
        if choice == "0" {
            menuExit = true
        } else {
            menuExit = false
        }
        defer { menuBusy = false }
        do {
            let data = try await postInput(choice)
            // A since poll may have already dropped this menu session.
            guard token != nil else { return }
            // Quit always leaves for the name and password screen.
            // A closed body does the same for a menu park.
            if responseClosed(data) || choice == "0" {
                await finishMenuUnlink()
                return
            }
            noteMenuFlag(data)
        } catch is NotConnected {
            if choice == "0" {
                await finishMenuUnlink()
            }
        } catch {
            if choice == "0" {
                await finishMenuUnlink()
                return
            }
            if token != nil {
                status = failureMessage(error)
            }
        }
    }

    /// `POST /v1/sessions/{id}/password` with `{current, new}` while the menu is up.
    /// Nil means the password was stored. Any other string is shown as-is when it
    /// is the game's own sentence, or a short message for 400/409/502/504.
    /// The passwords are never written to the status line or a log.
    func changePassword(current: String, new newPassword: String) async -> String? {
        if current.isEmpty || newPassword.isEmpty {
            return "Enter the current and new password."
        }
        do {
            let data = try await post("/password", ["current": current, "new": newPassword])
            let object = jsonObject(data) ?? [:]
            if boolValue(object, "ok") == true {
                password = newPassword
                let owner = character ?? name
                SessionSecrets.set(newPassword, account: SessionSecrets.slot(SessionSecrets.Account.password, owner))
                if owner.isEmpty == false {
                    let key = characterKey(owner)
                    if var slot = held[key] {
                        slot.password = newPassword
                        held[key] = slot
                    }
                }
                status = "Password changed."
                return nil
            }
            if let sentence = object["error"] as? String, sentence.isEmpty == false {
                return sentence
            }
            return "Could not change the password."
        } catch let failure as HTTPFailure {
            return passwordFailureMessage(status: failure.status, serverMessage: failure.message)
        } catch {
            return "Could not change the password."
        }
    }

    /// The welcome menu text includes `3) Delete this character.`
    /// ANSI is ignored. The button stays hidden until that line is present,
    /// so it does not appear before the game offers the choice.
    var menuOffersCharacterDelete: Bool {
        guard atMenu else { return false }
        return lines.contains { line in
            line.isServerLine && Ansi.plain(line.text).contains(Self.deleteMenuItem)
        }
    }

    /// Opens the delete dialog. Backgrounding must not send menu choice 0
    /// while this is up.
    func beginCharacterDelete() {
        guard atMenu, menuBusy == false else { return }
        characterDeleteSettled = false
        characterDeleted = false
        characterDeleteSent = false
        characterDeleteActive = true
    }

    /// Leaves the dialog. A password prompt that is still waiting gets a blank
    /// line, which the game treats as a cancelled delete and returns to the menu.
    func cancelCharacterDelete() async {
        guard menuBusy == false else { return }
        let abortPrompt = characterDeleteSent && atMenu == false && token != nil && sessionId != nil
        characterDeleteActive = false
        characterDeleteSent = false
        guard abortPrompt else { return }
        _ = try? await postInput("")
    }

    /// Menu choice `3`, then the same current password for both server prompts.
    /// Nil means the character was deleted and unlinked. Any other string is
    /// the game's own sentence, or a short message when the game did not answer.
    /// The password is never written to the status line, the transcript, or a log.
    func deleteCharacter(password: String) async -> String? {
        guard atMenu, characterDeleteActive, menuBusy == false else {
            return "Not at the menu."
        }
        if password.isEmpty {
            return "Enter your current password."
        }
        menuBusy = true
        defer { menuBusy = false }
        let startSeq = lastSeq
        do {
            _ = try await postInput("3")
            characterDeleteSent = true
        } catch is NotConnected {
            return "Not connected to the game."
        } catch {
            return failureMessage(error)
        }
        if characterDeleteSettled || characterDeleted { return nil }
        guard token != nil, sessionId != nil else {
            characterDeleteActive = false
            characterDeleteSent = false
            return "The game connection dropped."
        }
        switch await awaitCharacterDeleteSignal(after: startSeq, phase: .afterChoice) {
        case .immortal(let sentence):
            await awaitMenuAfterDelete()
            return sentence
        case .prompt1:
            break
        case .deleted:
            characterDeleted = true
            await finishDeletedCharacter()
            return nil
        case .cancelled(let sentence):
            await awaitMenuAfterDelete()
            return sentence
        case .prompt2, .timeout:
            return "The game did not answer."
        case .closed:
            return "The game connection dropped."
        }
        let afterFirst = lastSeq
        do {
            _ = try await postInput(password)
        } catch is NotConnected {
            return "Not connected to the game."
        } catch {
            return failureMessage(error)
        }
        if characterDeleteSettled || characterDeleted { return nil }
        guard token != nil, sessionId != nil else {
            characterDeleteActive = false
            characterDeleteSent = false
            return "The game connection dropped."
        }
        switch await awaitCharacterDeleteSignal(after: afterFirst, phase: .afterFirstPassword) {
        case .prompt2:
            break
        case .deleted:
            characterDeleted = true
            await finishDeletedCharacter()
            return nil
        case .cancelled(let sentence):
            await awaitMenuAfterDelete()
            return sentence
        case .immortal(let sentence):
            await awaitMenuAfterDelete()
            return sentence
        case .prompt1, .timeout:
            return "The game did not answer."
        case .closed:
            return "The game connection dropped."
        }
        let afterSecond = lastSeq
        do {
            _ = try await postInput(password)
        } catch is NotConnected {
            return "Not connected to the game."
        } catch {
            return failureMessage(error)
        }
        if characterDeleteSettled || characterDeleted { return nil }
        guard token != nil, sessionId != nil else {
            characterDeleteActive = false
            characterDeleteSent = false
            return "The game connection dropped."
        }
        switch await awaitCharacterDeleteSignal(after: afterSecond, phase: .afterSecondPassword) {
        case .deleted:
            characterDeleted = true
            await finishDeletedCharacter()
            return nil
        case .cancelled(let sentence):
            await awaitMenuAfterDelete()
            return sentence
        case .immortal(let sentence):
            await awaitMenuAfterDelete()
            return sentence
        case .prompt1, .prompt2, .timeout:
            return "The game did not answer."
        case .closed:
            return "The game connection dropped."
        }
    }

    @discardableResult
    func park(_ value: Bool) async -> Bool {
        let screen = screenGeneration
        let owner = sessionId
        let bearer = token
        let closingMenu = value && atMenu && characterDeleteActive == false
        parked = value
        if value, closingMenu == false {
            noteDisconnect()
        }
        // A menu park is about to drop the session. Leave the Keychain token
        // unset so a kill during the request cannot resume it.
        if token != nil, sessionId != nil, closingMenu == false {
            persistAccount()
        }
        do {
            guard let owner, let bearer else { return false }
            let data = try await post("/park", ["parked": value], sessionId: owner, bearer: bearer)
            // A switch or unlink during this request owns the screen now.
            guard screen == screenGeneration, self.sessionId == owner, token != nil else { return true }
            // Parking on the menu sends choice 0 and answers {"closed":true}.
            if responseClosed(data) {
                await finishMenuUnlink()
                return true
            }
            if closingMenu {
                menuExit = false
            }
            noteMenuFlag(data)
            status = value
                ? "Parked. Tells, death, combat start, idle, and link loss can notify."
                : "Live. Full transcript while the app is open."
            return true
        } catch {
            guard screen == screenGeneration, self.sessionId == owner else { return true }
            if token == nil {
                return true
            }
            if closingMenu {
                menuExit = false
            }
            if noteNotConnected(error) {
                stopLive()
                return false
            }
            status = failureMessage(error)
            return false
        }
    }

    /// Binds every logged-in character. The one on screen is the active character.
    /// `multi` is always true, so a bind does not unlink the others.
    func registerDevice(token hex: String, environment: String) async {
        let activeId = sessionId
        var pending: [(id: String, bearer: String, active: Bool)] = []
        for slot in held.values where slot.sessionId != activeId {
            pending.append((slot.sessionId, slot.token, false))
        }
        if let activeId, let token {
            pending.append((activeId, token, true))
        }
        for item in pending {
            let body: [String: Any] = [
                "token": hex,
                "environment": environment,
                "multi": true,
                "active": item.active
            ]
            do {
                _ = try await post("/device", body, sessionId: item.id, bearer: item.bearer)
                if item.active {
                    createdUnbound = false
                }
            } catch let failure as HTTPFailure {
                if failure.status == 409, Self.isDeviceLimit(message: failure.message) {
                    if item.active, createdUnbound {
                        createdUnbound = false
                        if atMenu {
                            await park(true)
                        } else {
                            status = Self.deviceFullMessage
                        }
                        return
                    }
                    if item.active {
                        status = Self.deviceFullMessage
                    }
                    continue
                }
                if item.active {
                    status = failure.message
                }
            } catch {
                if item.active {
                    status = failureMessage(error)
                }
            }
        }
        if token != nil, sessionId != nil, createdUnbound == false {
            await claimActive()
        }
    }

    func logout(closeMud: Bool) async {
        if closeMud {
            stopLive()
            do {
                try await post("/close", [:])
            } catch {
                // The MUD is already gone. Dropping the local bearer is the unlink.
                if notConnectedFailure(error) != nil {
                    await retireActiveCharacter(statusMessage: "Unlinked. The MUD session is closed.")
                    return
                }
                status = failureMessage(error)
                if token != nil {
                    startLive()
                }
                return
            }
            await retireActiveCharacter(statusMessage: "Unlinked. The MUD session is closed.")
            return
        }
        persistAccount()
        await setParked(true)
        // Leave the Keychain pair in place so the next enter can resume.
        cancelResumeReveal()
        token = nil
        notePrefsSession()
        status = "Parked. Resume keeps this character where they are."
    }

    /// Resume clears park on the server, so backgrounding has to park again.
    /// Backgrounding on the welcome menu unlinks: the server answers choice 0
    /// with {"closed":true}, and that drops the Keychain session.
    func sceneWentBackground() async {
        // The delete dialog is still the menu. Parking from here would send 0.
        if characterDeleteActive {
            return
        }
        let closingMenu = atMenu
        if closingMenu == false {
            noteDisconnect()
        }
        persistAccount()
        if closingMenu {
            menuExit = true
            clearSessionSecrets()
        }
        stopLive()
        guard token != nil, sessionId != nil else { return }
        await setParked(true)
    }

    func sceneBecameActive() async {
        checkAppStoreVersionIfDue()
        guard token != nil, sessionId != nil else { return }
        // Returning to the app refreshes the scrollback. It does not log in.
        outageLatched = false
        if isDetached {
            await catchUp()
            // Still detached: the banner stays and polling stays stopped.
            // A since that found the MUD attached again falls through and goes live.
            guard isDetached == false, token != nil, sessionId != nil else {
                notePrefsSession()
                return
            }
        }
        await setParked(false)
        // A menu park may have closed the session while this was waiting.
        guard token != nil, sessionId != nil else { return }
        if desiredParked == false {
            if lastParkOK {
                pendingUnpark = false
            }
            startLive()
        }
        notePrefsSession()
    }

    /// Fire-and-forget. Login, resume, and since also zero the counter.
    /// Older servers have no route and answer 404.
    func resetServerBadge() {
        guard token != nil, sessionId != nil else { return }
        Task { try? await post("/badge/reset", [:]) }
    }

    func catchUp() async {
        guard token != nil, sessionId != nil else { return }
        let epoch = liveEpoch
        let owner = sessionId
        // Launch resume can fail before any line is applied. The next poll
        // is still that backlog: a death in it must not stick on the bar.
        let staleBacklog = didApplyEntryBacklog == false
        if staleBacklog {
            beginReentry()
        }
        let outcome = await fetchSince(adoptDeath: staleBacklog == false)
        guard epoch == liveEpoch, sessionId == owner else {
            if staleBacklog {
                cancelReentry()
            }
            return
        }
        if staleBacklog {
            switch outcome {
            case .ready, .detached, .closed:
                endReentry()
            default:
                cancelReentry()
            }
        }
        switch outcome {
        case .ready:
            didAutoLogin = false
            outageLatched = false
            outageAlert = nil
            scheduleDeferredUpdateNotice()
            if pendingUnpark && inForeground && desiredParked == false {
                await setParked(false)
                if lastParkOK && desiredParked == false {
                    pendingUnpark = false
                }
            }
        case .offline:
            break
        case .outage(let kind):
            // The repeating since poll must not raise the dialog again.
            if outageLatched == false {
                reportOutage(kind)
            }
        case .closed:
            stopLive()
            await handleClosedSession()
        case .detached:
            // Scrollback stays. Stop the poll so a downed game is not retried
            // in the background. Reconnect opens the login screen.
            stopLive()
            return
        case .rejected:
            stopLive()
            _ = await handleRejectedSession(thenLogin: true)
        case .superseded:
            return
        }
    }

    /// `CFBundleShortVersionString`. Login and the opening create request send
    /// this as `appVersion`. A missing key is an empty string, which the server ignores.
    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private static let appStoreLookupURL = URL(string: "https://itunes.apple.com/lookup?id=6826510472")!
    private static let appStorePageURL = URL(string: "https://apps.apple.com/us/app/nilgiri-im/id6826510472")!
    /// One successful lookup per day. A failure does not move the timestamp.
    private static let appStoreCheckInterval: TimeInterval = 24 * 60 * 60

    /// Launch and every return to the foreground. A successful lookup is recorded
    /// and not repeated for a day. A failure is silent and leaves the timestamp
    /// alone, so the next foreground can try. This returns immediately.
    func checkAppStoreVersionIfDue() {
        guard appStoreLookupInFlight == false else { return }
        guard inForeground else { return }
        if defaults.object(forKey: StoreKey.appStoreCheckedAt) != nil {
            let last = defaults.double(forKey: StoreKey.appStoreCheckedAt)
            if Date().timeIntervalSince1970 - last < Self.appStoreCheckInterval {
                return
            }
        }
        appStoreLookupInFlight = true
        Task { await self.lookupAppStoreVersion() }
    }

    /// Update on the App Store alert. The page is the lookup's https `trackViewUrl`
    /// when that was usable, otherwise the Nilgiri IM store page.
    func openAppStoreUpdate() {
        let page = appStoreUpdate?.pageURL ?? appStoreUpdatePage ?? Self.appStorePageURL
        acknowledgeAppStoreUpdate()
        UIApplication.shared.open(page)
    }

    /// OK on the App Store alert. The session stays. A server update sentence
    /// is not stacked on top in the same launch.
    func acknowledgeAppStoreUpdate() {
        appStoreUpdate = nil
        pendingAppStore = nil
        pendingServerMessage = nil
        updateNoticeDismissed = true
    }

    private func lookupAppStoreVersion() async {
        defer { appStoreLookupInFlight = false }
        do {
            var request = URLRequest(url: Self.appStoreLookupURL)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return
            }
            guard let listing = Self.parseAppStoreListing(data) else { return }
            defaults.set(Date().timeIntervalSince1970, forKey: StoreKey.appStoreCheckedAt)
            presentAppStoreUpdateIfNewer(listing.version, page: listing.pageURL)
        } catch {
            // Offline, timeout, or a bad response. The next foreground tries again.
        }
    }

    private struct AppStoreListing {
        var version: String
        var pageURL: URL
    }

    /// `results[0].version`, plus `trackViewUrl` when it is an https URL.
    /// Anything else is a failed lookup and is not recorded.
    private static func parseAppStoreListing(_ data: Data) -> AppStoreListing? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let results = root["results"] as? [[String: Any]], let first = results.first else {
            return nil
        }
        guard let rawVersion = first["version"] as? String else { return nil }
        let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.isEmpty == false else { return nil }
        let page = httpsPage(first["trackViewUrl"] as? String) ?? appStorePageURL
        return AppStoreListing(version: version, pageURL: page)
    }

    private static func httpsPage(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              host.isEmpty == false
        else { return nil }
        return url
    }

    /// Alert only when the store listing is strictly newer. Equal and newer
    /// local builds (TestFlight, beta, a dev build) are left alone.
    private func presentAppStoreUpdateIfNewer(_ version: String, page: URL) {
        guard Self.storeVersionIsNewer(version, than: Self.appVersion) else { return }
        let notice = AppStoreUpdateNotice(version: version, pageURL: page)
        appStoreUpdatePage = page
        guard updateNoticeDismissed == false else { return }
        if appStoreUpdate != nil || pendingAppStore != nil {
            return
        }
        if updateNoticePresented || updateMessage != nil {
            return
        }
        if outageAlert != nil {
            pendingAppStore = notice
            pendingServerMessage = nil
            return
        }
        publishAppStoreUpdate(notice)
    }

    private func publishAppStoreUpdate(_ notice: AppStoreUpdateNotice) {
        pendingAppStore = nil
        pendingServerMessage = nil
        appStoreUpdatePage = notice.pageURL
        appStoreUpdate = notice
        updateNoticePresented = true
    }

    /// Dot-separated integer components. A missing component is 0, so `1.2`
    /// and `1.2.0` match, and `1.10.0` is newer than `1.2.0`.
    private static func storeVersionIsNewer(_ store: String, than installed: String) -> Bool {
        let storeParts = versionNumbers(store)
        let installedParts = versionNumbers(installed)
        let count = max(storeParts.count, installedParts.count)
        guard count > 0 else { return false }
        for index in 0..<count {
            let storePart = index < storeParts.count ? storeParts[index] : 0
            let installedPart = index < installedParts.count ? installedParts[index] : 0
            if storePart != installedPart {
                return storePart > installedPart
            }
        }
        return false
    }

    private static func versionNumbers(_ version: String) -> [Int] {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return [] }
        return trimmed.split(separator: ".", omittingEmptySubsequences: false).map { part in
            Int(part.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
    }

    private func passwordLogin() async {
        characterMissing = false
        guard name.isEmpty == false else { return }
        guard password.isEmpty == false else {
            if addingCharacter == false {
                token = nil
                notePrefsSession()
            }
            status = isDetached
                ? "Enter the password to reconnect."
                : "Enter the password to reattach the parked character."
            if isDetached {
                clearDetached()
            }
            return
        }
        // Block the catch-up poller from firing another login while this one is in flight.
        didAutoLogin = true
        let sameCharacter = nameMatchesHeld()
        let includeSince = sameCharacter && lines.isEmpty == false && lastSeq > 0
        var body: [String: Any] = [
            "name": name,
            "password": password,
            "color": true,
            "multi": true,
            "active": true,
            "appVersion": Self.appVersion
        ]
        if let device = PushRegistration.currentDevice() {
            body["deviceToken"] = device.hex
            body["environment"] = device.environment
        }
        if includeSince {
            body["since"] = NSNumber(value: lastSeq)
        }
        beginReentry()
        let screen = screenGeneration
        do {
            let data = try JSONSerialization.data(withJSONObject: body)
            var req = URLRequest(url: url("/v1/login"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard screen == screenGeneration else {
                cancelReentry()
                return
            }
            guard let http = resp as? HTTPURLResponse else {
                status = "Login failed."
                cancelReentry()
                return
            }
            if http.statusCode != 200, let sentence = deletedCharacterSentence(in: respData) {
                status = sentence
                characterMissing = false
                cancelReentry()
                if addingCharacter {
                    return
                }
                atMenu = false
                menuBusy = false
                stopLive()
                token = nil
                notePrefsSession()
                clearDetached()
                return
            }
            // Wizlock is a closed gate, not the MUD-down alert. Keep the
            // scrollback and the bearer so Reconnect can try again later.
            if http.statusCode == 403, let wizlock = Self.wizlockMessage(in: respData) {
                didAutoLogin = false
                cancelReentry()
                if addingCharacter {
                    status = wizlock
                    return
                }
                if token != nil {
                    markDetached(reason: wizlock)
                    return
                }
                status = wizlock
                return
            }
            if let kind = OutageKind.http(status: http.statusCode, data: respData) {
                // Leave the Keychain pair in place. Retry resumes it.
                // This was not a rejected login, so the one automatic re-login stays armed.
                didAutoLogin = false
                if isDetached {
                    markDetached(reason: kind.message)
                }
                reportOutage(kind)
                cancelReentry()
                return
            }
            if http.statusCode == 409, Self.isDeviceLimit(respData) {
                // No session was created. Do not /close, and do not drop whoever is on screen.
                status = Self.deviceFullMessage
                cancelReentry()
                if isDetached, addingCharacter == false {
                    markDetached(reason: Self.deviceFullMessage)
                }
                return
            }
            if http.statusCode == 401 {
                // Wrong password leaves the parked session alone. Do not close it.
                status = (try? JSONDecoder().decode(ErrorResponse.self, from: respData))?.error
                    ?? "Login failed (401)"
                characterMissing = Self.indicatesMissingCharacter(status)
                cancelReentry()
                if addingCharacter {
                    return
                }
                atMenu = false
                menuBusy = false
                stopLive()
                token = nil
                notePrefsSession()
                clearDetached()
                return
            }
            if http.statusCode != 200 {
                let message = (try? JSONDecoder().decode(ErrorResponse.self, from: respData))?.error
                    ?? "Login failed (\(http.statusCode))"
                status = message
                characterMissing = Self.indicatesMissingCharacter(status) || http.statusCode == 404
                cancelReentry()
                if addingCharacter {
                    return
                }
                // A dead restore stays on its scrollback for anything except a
                // missing session. Boot failures must not dump the reader to Unlink.
                if isDetached, http.statusCode != 404 {
                    markDetached(reason: loginFailureBanner(respData, fallback: message))
                    return
                }
                atMenu = false
                menuBusy = false
                token = nil
                notePrefsSession()
                clearDetached()
                return
            }
            let login = try JSONDecoder().decode(LoginResponse.self, from: respData)
            let previous = character
            let switching = previous != nil && namesEqual(previous ?? "", login.character) == false
            if switching {
                snapshotActive()
                stopLive()
            }
            createdUnbound = false
            noteDeviceCounts(bound: login.deviceBound, count: login.deviceCount, limit: login.deviceLimit)
            addingCharacter = false
            choosingCharacter = false
            characterPickerPresented = false
            characterPickerLocked = false
            adoptCharacter(login.character)
            token = login.token
            sessionId = login.sessionId
            parked = login.parked ?? false
            savedName = name
            // A brand-new session has nothing to split. Older servers omit both flags.
            // A live reattach is resumed with no disconnectedAt: the device-clock
            // marker is the fallback. A restored login repeats the since value;
            // that instant is already shown, so it must not add a second row.
            let serverDisconnectedAt = login.resumed == false ? nil : login.disconnectedAt
            if login.resumed == false {
                clearDisconnectMarker()
                clearShownDisconnect()
                cancelResumeReveal()
            }
            let wasDetached = isDetached
            if switching == false && login.resumed == true && includeSince {
                append(
                    login.lines ?? [],
                    animatedScroll: true,
                    serverDisconnectedAt: serverDisconnectedAt,
                    adoptDeath: false
                )
            } else {
                replaceTranscript(
                    login.lines ?? [],
                    animatedScroll: true,
                    serverDisconnectedAt: serverDisconnectedAt,
                    trustCursor: switching == false && login.resumed != false && nameMatchesHeld()
                )
                if includeSince && lines.isEmpty {
                    lastSeq = 0
                    persistCursor()
                }
            }
            // `resumed` only means the saved buffer was reused. Explicit menu
            // and state win. When both are absent, the lines that just arrived
            // decide. A detached reconnect with nothing to read stays on the
            // welcome menu, which is where a combined restart lands.
            applyArrivedMenu(
                menu: login.menu,
                state: login.state,
                whenAbsent: menuFallback(
                    loginLines: login.lines,
                    wasDetached: wasDetached,
                    resumed: login.resumed
                )
            )
            clearDetached()
            // Before the next await, so a replayed DEAD is gone before the bar paints.
            endReentry()
            persistAccount()
            if switching {
                resetServerBadge()
            }
            noteUpdateMessage(login.updateMessage)
            await settleAfterResume(announcement: arrivalAnnouncement(login.character, resumed: login.resumed))
        } catch {
            guard screen == screenGeneration else {
                cancelReentry()
                return
            }
            cancelReentry()
            if let kind = OutageKind.transport(error) {
                didAutoLogin = false
                if isDetached {
                    markDetached(reason: kind.message)
                }
                reportOutage(kind)
                return
            }
            if isDetached, addingCharacter == false {
                markDetached(reason: failureMessage(error))
                return
            }
            status = failureMessage(error)
        }
    }

    /// Bearer token never expires. Prefer GET since, then unpark, before logging in again.
    /// A detached restore (`closed` with `resumed`) has already placed the divider.
    /// The caller logs in next and must not wipe that transcript.
    private func resumeDirect() async -> ResumeOutcome {
        beginReentry()
        let outcome = await fetchSince(adoptDeath: false)
        switch outcome {
        case .ready, .detached, .closed:
            // The since body is history. DEAD in it is not a new death.
            endReentry()
        case .superseded:
            cancelReentry()
            return .superseded
        default:
            cancelReentry()
        }
        guard outcome == .ready else { return outcome }
        // Linkdead resume is already in the game. A session left on the menu
        // shows the panel and does not send 1.
        let announcement: String
        if atMenu, let character, character.isEmpty == false {
            announcement = "At the menu as \(character)."
        } else {
            announcement = character.map { "Resumed \($0)." } ?? "Resumed parked session."
        }
        await settleAfterResume(announcement: announcement)
        return .ready
    }

    /// `adoptDeath` is false for the login and launch backlog. The steady
    /// poll keeps the default, so a death that arrives while playing still
    /// updates the header when the stream is down.
    private func fetchSince(adoptDeath: Bool = true) async -> ResumeOutcome {
        guard let token, let owner = sessionId, owner.isEmpty == false else { return .rejected }
        let epoch = liveEpoch
        let seq = lines.isEmpty ? Int64(0) : lastSeq
        guard let requestURL = sessionURL("/since/\(seq)", sessionId: owner) else { return .rejected }
        var req = URLRequest(url: requestURL)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            // A switch stops the old poll. Its body is the previous character's.
            guard liveEpoch == epoch, self.sessionId == owner else { return .superseded }
            // Menu unlink clears the token. A late since must not log in again.
            guard self.token != nil else { return .offline }
            guard let http = resp as? HTTPURLResponse else { return .offline }
            switch http.statusCode {
            case 200:
                guard let since = try? JSONDecoder().decode(SinceResponse.self, from: data) else {
                    return .offline
                }
                // Apply lines and disconnectedAt before looking at closed.
                // A restored session's first since is closed and resumed, and
                // that response is what places the divider.
                if lines.isEmpty {
                    replaceTranscript(
                        since.lines,
                        animatedScroll: true,
                        serverDisconnectedAt: since.disconnectedAt
                    )
                } else {
                    append(
                        since.lines,
                        animatedScroll: true,
                        serverDisconnectedAt: since.disconnectedAt,
                        adoptDeath: adoptDeath
                    )
                }
                applyArrivedMenu(menu: since.menu, state: since.state, whenAbsent: .keep)
                let connected = connectedFlag(in: data)
                // A restored session is closed and resumed, with the MUD gone.
                // `connected: false` is the same once the server sends it,
                // including when `resumed` is left out. The lines above stay.
                if connected == false || (since.closed && since.resumed == true) {
                    markDetached(reason: nil)
                    return .detached
                }
                if since.closed {
                    clearDetached()
                    return .closed
                }
                clearDetached()
                return .ready
            case 403:
                if let wizlock = Self.wizlockMessage(in: data) {
                    markDetached(reason: wizlock)
                    return .detached
                }
                return .rejected
            case 401, 404:
                return .rejected
            default:
                if let kind = OutageKind.http(status: http.statusCode, data: data) {
                    return .outage(kind)
                }
                return .offline
            }
        } catch {
            if liveEpoch != epoch || self.sessionId != owner {
                return .superseded
            }
            if let kind = OutageKind.transport(error) {
                return .outage(kind)
            }
            return .offline
        }
    }

    /// Shows the outage alert once for this attempt and does not drop the bearer.
    private func holdSessionThroughOutage(_ kind: OutageKind) {
        reportOutage(kind)
        pendingUnpark = true
        startLive()
    }

    /// Login, resume, reconnect, and character creation share this.
    /// Since polling calls it only while `outageLatched` is false.
    /// `retry` is recorded only when this call is the one that shows the alert.
    private func reportOutage(_ kind: OutageKind, retry: OutageFollowUp = .login) {
        outageLatched = true
        status = kind.message
        guard outageAlert == nil else { return }
        outageFollowUp = retry
        // The outage dialog takes the screen. The update notice comes back after OK.
        stashUpdateNoticeForOutage()
        outageAlert = kind
    }

    /// Login reattach and a successful token resume both clear park.
    /// In the background that has to be put back; in front, go live.
    /// The event stream does not replay the buffer, so since has already run.
    private func settleAfterResume(announcement: String) async {
        outageLatched = false
        outageAlert = nil
        scheduleDeferredUpdateNotice()
        persistAccount()
        await claimActive()
        let foreground = inForeground
        pendingUnpark = foreground == false
        await setParked(foreground ? false : true)
        notePrefsSession()
        guard desiredParked == false else { return }
        if lastParkOK {
            status = announcement
            pendingUnpark = false
        } else {
            pendingUnpark = true
        }
        startLive()
        await PushRegistration.flush(session: self)
    }

    /// Entering a detached session after the player taps Log in.
    /// Launch, return, and the poll do not call this.
    private func autoPasswordLogin(bypassBackoff: Bool = false) async {
        if isDetached {
            await reconnectDetached(bypassBackoff: bypassBackoff)
            return
        }
        guard didAutoLogin == false else {
            token = nil
            notePrefsSession()
            await showRemainingOrLogin(statusMessage: "Could not reattach the parked session.")
            return
        }
        await passwordLogin()
        if token == nil, rosterNames.isEmpty == false {
            await showRemainingOrLogin(statusMessage: status)
        }
    }

    /// Reconnect banner. Stops polling and opens the login screen so any
    /// character can be chosen. The Keychain bearer stays, and the scrollback
    /// stays in memory for the next login. This does not enter the game.
    func reconnect() {
        let keepName = (character ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        let keepPassword = resolvedPassword(for: keepName)
        stopLive()
        screenGeneration += 1
        reconnectInFlight = false
        reconnecting = false
        if keepName.isEmpty == false {
            assignNameFromApp(keepName)
            savedName = keepName
        }
        if keepPassword.isEmpty == false {
            password = keepPassword
        }
        // Write the bearer before clearing the in-memory copy. A later Log in
        // can resume this scrollback. Other characters' tokens are not dropped.
        persistAccount()
        token = nil
        sessionId = nil
        pendingRaidHandoff = nil
        choosingCharacter = false
        characterPickerPresented = false
        characterPickerLocked = false
        addingCharacter = false
        atMenu = false
        menuBusy = false
        menuExit = false
        characterDeleteActive = false
        clearDetached()
        let tokenSaved = keepName.isEmpty == false
            && SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.token, keepName)) != nil
        let sessionSaved = keepName.isEmpty == false
            && SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.sessionId, keepName)) != nil
        savedTokenAvailable = tokenSaved && sessionSaved
        notePrefsSession()
        status = "Log in to reconnect."
    }

    /// Posts `/v1/login` for the on-screen detached session.
    /// Only an explicit Log in reaches this. Overlapping calls share one attempt.
    private func reconnectDetached(bypassBackoff: Bool) async {
        guard isDetached else { return }
        guard token != nil, sessionId != nil else { return }
        if reconnectInFlight {
            guard bypassBackoff else { return }
            let generation = screenGeneration
            while reconnectInFlight {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard generation == screenGeneration, isDetached, token != nil else { return }
        }
        if bypassBackoff == false, Date() < reconnectNotBefore { return }
        if password.isEmpty {
            let saved = resolvedPassword(for: character ?? name)
            if saved.isEmpty == false {
                password = saved
            }
        }
        if password.isEmpty {
            // No saved password. Leave the Keychain token so the next login can
            // resume, and do not make them open Unlink to get the form.
            stopLive()
            token = nil
            notePrefsSession()
            status = "Enter the password to reconnect."
            return
        }
        let generation = screenGeneration
        reconnectInFlight = true
        reconnecting = true
        status = reconnectBannerText
        defer {
            reconnectInFlight = false
            reconnecting = false
            if isDetached, generation == screenGeneration {
                status = reconnectBannerText
            }
        }
        await passwordLogin()
        guard generation == screenGeneration else { return }
        if isDetached {
            // Stay on the scrollback. The poll must not retry the login.
            reconnectAttempt += 1
            let delay = min(30.0, pow(2.0, Double(min(reconnectAttempt, 5))))
            reconnectNotBefore = Date().addingTimeInterval(delay)
            stopLive()
        } else {
            reconnectAttempt = 0
            reconnectNotBefore = .distantPast
        }
    }

    /// Scrollback stays. The command bar comes down. A nil reason keeps a
    /// wizlock sentence that is already showing.
    private func markDetached(reason: String?) {
        if let text = bannerReason(reason) {
            detachReason = text
        } else if detachReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            detachReason = "Disconnected from the game."
        }
        isDetached = true
        if reconnecting == false {
            status = detachReason ?? "Disconnected from the game."
        }
    }

    /// The MUD is attached again. Backoff resets. The transcript is not rewritten.
    private func clearDetached() {
        reconnectAttempt = 0
        reconnectNotBefore = .distantPast
        guard isDetached || detachReason != nil else { return }
        isDetached = false
        detachReason = nil
    }

    /// ANSI comes off for the banner. The stored lines are not passed through here.
    private func bannerReason(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let plain = Ansi.plain(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : plain
    }

    /// `403` `{"error":"wizlocked","message":...}`. Nil for every other body,
    /// so this is never turned into the unavailable alert.
    private static func wizlockMessage(in data: Data) -> String? {
        guard data.isEmpty == false,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let error = (object["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard error.compare("wizlocked", options: .caseInsensitive) == .orderedSame else { return nil }
        let message = (object["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if message.isEmpty { return "The game is wizlocked." }
        let plain = Ansi.plain(message).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? "The game is wizlocked." : plain
    }

    /// Prefer the server's `message` on the banner. `fallback` is the `error` code.
    private func loginFailureBanner(_ data: Data, fallback: String) -> String {
        if let object = jsonObject(data), let message = bannerReason(object["message"] as? String) {
            return message
        }
        let trimmed = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Could not reconnect." : trimmed
    }

    /// Disconnect `data` that arrived without a usable `event:` line.
    /// A transcript line has `seq` and is not this.
    private func disconnectPayload(_ payload: String) -> Bool {
        guard let data = payload.data(using: .utf8), let object = jsonObject(data) else { return false }
        guard boolValue(object, "connected") == false else { return false }
        return object["seq"] == nil
    }

    /// `connected` on a since body. Nil when this server does not send it.
    private func connectedFlag(in data: Data) -> Bool? {
        guard let object = jsonObject(data) else { return nil }
        return boolValue(object, "connected")
    }

    private func jsonEpochMillis(_ value: Any?) -> Int64? {
        guard let value, (value is NSNull) == false else { return nil }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let ms = number.doubleValue
        guard ms.isFinite, ms > 0, ms < Double(Int64.max) else { return nil }
        return Int64(ms.rounded())
    }

    /// Keeps the last park request aligned with the latest foreground or background.
    private func setParked(_ value: Bool) async {
        desiredParked = value
        if parkApplying {
            await withCheckedContinuation { continuation in
                parkWaiters.append(continuation)
            }
            return
        }
        parkApplying = true
        while token != nil, sessionId != nil {
            let target = desiredParked
            lastParkOK = await park(target)
            if desiredParked == target {
                break
            }
        }
        parkApplying = false
        let waiters = parkWaiters
        parkWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func dropClosedSession() async {
        let keepName = character ?? name
        let keepPassword = resolvedPassword(for: keepName)
        forgetActiveToken()
        name = keepName
        password = keepPassword
        if keepPassword.isEmpty == false && keepName.isEmpty == false {
            assignNameFromApp(keepName)
            await passwordLogin()
            if token != nil { return }
        }
        await showRemainingOrLogin(statusMessage: "MUD session closed (idle, unlink, or logout).")
    }

    private func hydrateSavedSession() {
        let owner = character ?? name
        guard owner.isEmpty == false else { return }
        if token == nil {
            token = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.token, owner))
        }
        if sessionId == nil {
            sessionId = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.sessionId, owner))
        }
    }

    private func persistAccount() {
        let owner = character ?? name
        if owner.isEmpty == false {
            if let token, token.isEmpty == false {
                SessionSecrets.set(token, account: SessionSecrets.slot(SessionSecrets.Account.token, owner))
            }
            if let sessionId, sessionId.isEmpty == false {
                SessionSecrets.set(sessionId, account: SessionSecrets.slot(SessionSecrets.Account.sessionId, owner))
            }
            if password.isEmpty == false {
                SessionSecrets.set(password, account: SessionSecrets.slot(SessionSecrets.Account.password, owner))
            }
        }
        if name.isEmpty == false {
            defaults.set(name, forKey: StoreKey.name)
            savedName = name
        }
        if let character, character.isEmpty == false {
            defaults.set(character, forKey: StoreKey.character)
            rememberCharacter(character)
        }
        persistCursor()
        savedTokenAvailable = token != nil && sessionId != nil
        snapshotActive()
    }

    private func persistCursor() {
        defaults.set(String(lastSeq), forKey: scopedKey(StoreKey.lastSeq))
    }

    private func clearSessionSecrets() {
        let owner = character ?? name
        if owner.isEmpty == false {
            SessionSecrets.set(nil, account: SessionSecrets.slot(SessionSecrets.Account.token, owner))
            SessionSecrets.set(nil, account: SessionSecrets.slot(SessionSecrets.Account.sessionId, owner))
        }
        SessionSecrets.set(nil, account: SessionSecrets.Account.token)
        SessionSecrets.set(nil, account: SessionSecrets.Account.sessionId)
        savedTokenAvailable = false
    }

    private func startLive() {
        stopLive()
        streamTask = Task { await stream() }
        pollTask = Task { await pollLive() }
    }

    private func stopLive() {
        // Bump before cancel so a response that already arrived still sees it.
        liveEpoch += 1
        if streamAttached {
            streamAttached = false
            streamGeneration += 1
        }
        pollSleeper?.wake()
        pollSleeper = nil
        streamTask?.cancel()
        pollTask?.cancel()
        streamTask = nil
        pollTask = nil
    }

    /// `/since` is the fallback when the event stream is down, and a slow
    /// heartbeat while it is up. The server's since handler clears the push
    /// badge and reports a closed session; the stream does not. The stream
    /// also does not replay the buffer, so the tick just after it attaches
    /// closes the gap. A drop wakes the sleep and the short interval resumes.
    private func pollLive() async {
        while Task.isCancelled == false {
            let generation = streamGeneration
            await catchUp()
            if Task.isCancelled { return }
            if streamAttached, streamGeneration != generation {
                await catchUp()
                if Task.isCancelled { return }
            }
            let interval = streamAttached ? Self.liveHeartbeatNanoseconds : Self.livePollNanoseconds
            await waitForStreamChange(nanoseconds: interval)
        }
    }

    /// Returns when the interval elapses, the stream attaches or drops, or this task is cancelled.
    private func waitForStreamChange(nanoseconds: UInt64) async {
        let generation = streamGeneration
        let sleeper = PollSleeper()
        pollSleeper = sleeper
        defer {
            if pollSleeper === sleeper {
                pollSleeper = nil
            }
        }
        if streamGeneration != generation || Task.isCancelled {
            return
        }
        await sleeper.wait(nanoseconds: nanoseconds)
    }

    /// The event-stream body is open, or it just closed. Wakes the poll so the
    /// interval matches the new state on the next tick.
    private func noteStreamAttached(_ attached: Bool) {
        guard streamAttached != attached else { return }
        streamAttached = attached
        streamGeneration += 1
        pollSleeper?.wake()
    }

    private func stream() async {
        if Task.isCancelled { return }
        guard let token, let owner = sessionId, owner.isEmpty == false,
              let requestURL = sessionURL("/stream", sessionId: owner) else { return }
        let epoch = liveEpoch
        var req = URLRequest(url: requestURL)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (bytes, _) = try await URLSession.shared.bytes(for: req)
            if Task.isCancelled || liveEpoch != epoch || self.sessionId != owner || self.token == nil {
                return
            }
            // Lines that landed after the last since and before this body
            // opened are not on the stream. The poll does one catch-up when
            // this flips, then waits out the heartbeat.
            noteStreamAttached(true)
            defer {
                if liveEpoch == epoch {
                    noteStreamAttached(false)
                }
            }
            var eventName = ""
            var sawDisconnect = false
            for try await line in bytes.lines {
                if Task.isCancelled || liveEpoch != epoch || self.sessionId != owner || self.token == nil {
                    return
                }
                if line.isEmpty {
                    eventName = ""
                    continue
                }
                // Comment lines carry the menu flag only. Game text stays on data lines.
                // The server answers PRESS RETURN; this client does not send it.
                if line.hasPrefix(":") {
                    if applyMenuComment(line), reconnectInFlight == false {
                        clearDetached()
                    }
                    continue
                }
                if line.lowercased().hasPrefix("event:") {
                    eventName = String(line.dropFirst(6))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    continue
                }
                if line.hasPrefix("data:") {
                    let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if eventName == "disconnected" || disconnectPayload(payload) {
                        sawDisconnect = true
                        noteStreamDisconnected(payload)
                        eventName = ""
                        continue
                    }
                    eventName = ""
                    if let data = payload.data(using: .utf8),
                       let dto = try? JSONDecoder().decode(LineDTO.self, from: data) {
                        // A game line means this stream is attached. Don't clear a
                        // banner out from under a re-login that is already posting.
                        if reconnectInFlight == false {
                            clearDetached()
                        }
                        append([dto])
                    }
                    continue
                }
            }
            if Task.isCancelled == false, liveEpoch == epoch, self.sessionId == owner, sawDisconnect == false {
                noteDisconnect()
                status = "Live stream dropped; polling catch-up."
            }
        } catch {
            if Task.isCancelled || liveEpoch != epoch || self.sessionId != owner { return }
            if let urlError = error as? URLError, urlError.code == .cancelled { return }
            noteDisconnect()
            status = "Live stream dropped; polling catch-up."
        }
    }

    private func replaceTranscript(
        _ incoming: [LineDTO],
        animatedScroll: Bool = false,
        serverDisconnectedAt: Int64? = nil,
        trustCursor: Bool = true
    ) {
        // Another character's saved cursor is not a gap in this transcript.
        let seenSeq = trustCursor ? lastSeq : 0
        exitScan.reset()
        // A replaced buffer is not the tail of a live partial line.
        canonicalCarry = ""
        resetColourCarry()
        var shown: [LineDTO] = []
        var maxSeq: Int64 = 0
        for line in incoming {
            noteCanonicalName(line.text)
            if line.seq > maxSeq {
                maxSeq = line.seq
            }
            noteRaidHandoff(line, live: false)
            let shownLine = presentable(line, live: false, adoptDeath: false)
            absorbColour(raw: line, shown: shownLine)
            guard let shownLine else { continue }
            exitScan.consume(textForExitScan(line, shown: shownLine))
            shown.append(shownLine)
        }
        noteRoomExits()
        commitVitals()
        lastSeq = maxSeq
        // Keep the newest window before the separator is placed, so a long
        // replace does not anchor the gap in lines that are about to be dropped.
        let window = shown.count > Self.transcriptCap ? Array(shown.suffix(Self.transcriptCap)) : shown
        publishLines(
            trimmed(applyingDisconnectSeparator(
                window,
                seenSeq: seenSeq,
                serverDisconnectedAt: serverDisconnectedAt
            )),
            animatedScroll: animatedScroll
        )
        persistCursor()
    }

    /// Drop a handoff the play screen has already consumed, or one that arrived
    /// after logout.
    func consumeRaidHandoff() {
        pendingRaidHandoff = nil
    }

    private func append(
        _ incoming: [LineDTO],
        animatedScroll: Bool = false,
        serverDisconnectedAt: Int64? = nil,
        adoptDeath: Bool = true
    ) {
        let seenSeq = lastSeq
        var added: [LineDTO] = []
        if incoming.isEmpty == false {
            added.reserveCapacity(incoming.count)
        }
        for line in incoming {
            // A prompt-only update can reuse a seq the scroll already showed,
            // or a later poll can repeat the death lines. Header changes still
            // run; the scroll does not gain a second copy.
            let fresh = line.seq > lastSeq
            if fresh {
                // Fresh lines after login/resume still launch. A replaced
                // transcript stays quiet so an old JSON row does not reopen.
                noteRaidHandoff(line, live: true)
            }
            let shownLine = presentable(
                line,
                live: fresh,
                adoptDeath: fresh && adoptDeath
            )
            if fresh {
                // A repeated seq is not the next chunk of a split line.
                noteCanonicalName(line.text)
                lastSeq = line.seq
                // Colour is walked on the raw line, including a prompt-only
                // line that `presentable` does not show.
                absorbColour(raw: line, shown: shownLine)
            }
            if fresh, isRaidControlLine(line) {
                added.append(
                    LineDTO(
                        seq: line.seq,
                        at: line.at,
                        kind: "other",
                        text: "Entering the 3D raid…",
                        localID: "raid-handoff-\(line.seq)"
                    )
                )
                continue
            }
            guard let shownLine else { continue }
            if fresh {
                // Exits are read with the prompt removed, which is the stored
                // line while Show HMV in scrollback is off. A repeated seq is
                // not read again, and the stored line is not rewritten.
                exitScan.consume(textForExitScan(line, shown: shownLine))
                added.append(shownLine)
            }
        }
        noteRoomExits()
        commitVitals()
        // A gap row is the only edit that is not "new lines on the end".
        // While none is pending, a duplicate poll must not copy the scrollback,
        // and an append must not compare every stored line to itself.
        let gapPending = serverDisconnectedAt != nil
            || defaults.object(forKey: scopedKey(StoreKey.disconnectAt)) != nil
        if added.isEmpty && gapPending == false {
            persistCursor()
            return
        }
        var next = lines
        next.append(contentsOf: added)
        if gapPending {
            next = applyingDisconnectSeparator(
                next,
                seenSeq: seenSeq,
                serverDisconnectedAt: serverDisconnectedAt
            )
            publishLines(trimmed(next), animatedScroll: animatedScroll)
        } else {
            let published = trimmed(next)
            // The new rows are still on the end unless the chunk trim ate them.
            // Same length and same last id can still differ in the middle, so
            // that case keeps the full compare.
            let tailGrew = published.count != lines.count || published.last?.id != lines.last?.id
            publishLines(published, animatedScroll: animatedScroll, knownChanged: tailGrew)
        }
        persistCursor()
    }

    /// One assignment so the transcript lays out once, with the separator already
    /// in place. The pending flag is set first so that layout does not snap to
    /// the bottom before the reveal can run.
    /// `knownChanged` skips the element walk when the caller already proved the
    /// arrays differ. Line text is not compared or rewritten here.
    private func publishLines(_ next: [LineDTO], animatedScroll: Bool, knownChanged: Bool = false) {
        pruneColourStarts(to: next)
        if knownChanged == false, next == lines { return }
        if animatedScroll, let separatorID = revealSeparatorID(previous: lines, next: next),
           separatorID != resumeSeparatorID {
            resumeSeparatorID = separatorID
            pendingResumeReveal = true
        }
        lines = next
    }

    /// Publishes the listing the scanner committed, if it changed.
    /// The transcript lines are left as they were.
    private func noteRoomExits() {
        let scanned = exitScan.listing
        guard scanned != roomExits else { return }
        roomExits = scanned
    }

    /// Drops a listing with the transcript it came from.
    private func forgetRoomExits() {
        exitScan.reset()
        guard roomExits != nil else { return }
        roomExits = nil
    }

    /// The transcript calls this after the ease to the bottom has finished.
    func finishResumeReveal(separatorID: String) {
        guard resumeSeparatorID == separatorID else { return }
        pendingResumeReveal = false
    }

    private func cancelResumeReveal() {
        guard pendingResumeReveal else { return }
        pendingResumeReveal = false
    }

    /// Separator that splits lines the user had seen from lines added in this update.
    /// A separator already revealed is returned too, and the caller skips it when
    /// its id matches `resumeSeparatorID`, so later catch-up does not replay the ease.
    private func revealSeparatorID(previous: [LineDTO], next: [LineDTO]) -> String? {
        let previousIDs = Set(previous.map(\.id))
        if let inserted = next.last(where: { $0.isSeparator && previousIDs.contains($0.id) == false }) {
            return inserted.id
        }
        guard let index = next.lastIndex(where: { $0.isSeparator }) else { return nil }
        let addedAfter = next.suffix(from: next.index(after: index)).contains {
            $0.isServerLine && previousIDs.contains($0.id) == false
        }
        guard addedAfter else { return nil }
        return next[index].id
    }

    /// First disconnect wins until a resume actually inserts the separator.
    /// The stamp prefers a later server `disconnectedAt`; this only freezes the
    /// device clock and the last seq the user had seen.
    private func noteDisconnect() {
        guard token != nil, sessionId != nil else { return }
        guard defaults.object(forKey: scopedKey(StoreKey.disconnectAt)) == nil else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: scopedKey(StoreKey.disconnectAt))
        defaults.set(String(lastSeq), forKey: scopedKey(StoreKey.disconnectSeq))
        defaults.set(character ?? name, forKey: scopedKey(StoreKey.disconnectName))
        defaults.removeObject(forKey: scopedKey(StoreKey.disconnectServerMs))
    }

    private func clearDisconnectMarker() {
        defaults.removeObject(forKey: scopedKey(StoreKey.disconnectAt))
        defaults.removeObject(forKey: scopedKey(StoreKey.disconnectSeq))
        defaults.removeObject(forKey: scopedKey(StoreKey.disconnectName))
        defaults.removeObject(forKey: scopedKey(StoreKey.disconnectServerMs))
    }

    private func clearShownDisconnect() {
        defaults.removeObject(forKey: scopedKey(StoreKey.shownDisconnectMs))
    }

    private func shownDisconnectMs() -> Int64? {
        guard let raw = defaults.string(forKey: scopedKey(StoreKey.shownDisconnectMs)),
              let ms = Int64(raw), ms > 0 else { return nil }
        return ms
    }

    private func storedServerDisconnectMs() -> Int64? {
        guard let raw = defaults.string(forKey: scopedKey(StoreKey.disconnectServerMs)),
              let ms = Int64(raw), ms > 0 else { return nil }
        return ms
    }

    /// Remembers a server instant only when it is newer than the last separator drawn.
    private func stashServerDisconnect(_ reportedMs: Int64?) {
        guard let reportedMs, isNewerServerInstant(reportedMs) else { return }
        defaults.set(String(reportedMs), forKey: scopedKey(StoreKey.disconnectServerMs))
    }

    /// A missing record is older than any positive `disconnectedAt`.
    private func isNewerServerInstant(_ reportedMs: Int64) -> Bool {
        guard reportedMs > 0 else { return false }
        guard let shown = shownDisconnectMs() else { return true }
        return reportedMs > shown
    }

    /// Places one local separator after the last server line the user had already
    /// seen. A login or since `disconnectedAt` newer than the last separator is
    /// enough — the app does not also need to have watched the drop. The device
    /// clock is the fallback when the field is absent. The stamp is an absolute
    /// `Date`, formatted later in `TimeZone.current`. The separator is not a
    /// server seq, so `lastSeq` stays the since cursor.
    private func applyingDisconnectSeparator(
        _ source: [LineDTO],
        seenSeq: Int64 = 0,
        serverDisconnectedAt: Int64? = nil
    ) -> [LineDTO] {
        let reportedMs = serverDisconnectedAt.flatMap { $0 > 0 ? $0 : nil }
        if disconnectMarkerNameMismatch() {
            clearDisconnectMarker()
        }
        if defaults.object(forKey: scopedKey(StoreKey.disconnectAt)) != nil {
            stashServerDisconnect(reportedMs)
        } else if let reportedMs, isNewerServerInstant(reportedMs), seenSeq > 0 {
            // Server restart or a drop this process never observed. Remember the
            // instant so a later line can still land under the same gap.
            defaults.set(Double(reportedMs) / 1000, forKey: scopedKey(StoreKey.disconnectAt))
            defaults.set(String(seenSeq), forKey: scopedKey(StoreKey.disconnectSeq))
            defaults.set(character ?? name, forKey: scopedKey(StoreKey.disconnectName))
            defaults.set(String(reportedMs), forKey: scopedKey(StoreKey.disconnectServerMs))
        }
        guard defaults.object(forKey: scopedKey(StoreKey.disconnectAt)) != nil else { return source }
        let disconnectSeq = Int64(defaults.string(forKey: scopedKey(StoreKey.disconnectSeq)) ?? "") ?? 0
        let hasNewLine = source.contains { $0.isServerLine && $0.seq > disconnectSeq }
        let hasAnchor = source.contains { $0.isServerLine && $0.seq <= disconnectSeq }
        // Device-only gaps wait for a line after the drop. A newer server instant
        // is drawn as soon as the lines the user had seen are on screen.
        if hasNewLine == false {
            guard storedServerDisconnectMs() != nil, hasAnchor else { return source }
        }
        // Both instants are absolute. The device clock is the fallback when the
        // server omits `disconnectedAt`. Display formats either one in TimeZone.current.
        let deviceDate = Date(timeIntervalSince1970: defaults.double(forKey: scopedKey(StoreKey.disconnectAt)))
        let serverMs = storedServerDisconnectMs()
        let disconnected = serverMs.map(DisconnectSeparator.date(epochMilliseconds:)) ?? deviceDate
        let stamp = DisconnectSeparator.stamp(at: disconnected)
        var next = source
        let afterSeen = next.lastIndex(where: { $0.isServerLine && $0.seq <= disconnectSeq })
        let insertAt = afterSeen.map { $0 + 1 } ?? 0
        // One row for this gap. A separator already at the insert point, or the same
        // stamp already in the transcript, means the device clock and the server
        // instant must not each add a line.
        let alreadyShown = next.contains { $0.isSeparator && $0.text == stamp }
        if (next.indices.contains(insertAt) && next[insertAt].isSeparator) || alreadyShown {
            if let serverMs { defaults.set(String(serverMs), forKey: scopedKey(StoreKey.shownDisconnectMs)) }
            clearDisconnectMarker()
            return next
        }
        let atMs = serverMs ?? Int64((disconnected.timeIntervalSince1970 * 1000.0).rounded())
        next.insert(
            LineDTO(
                seq: -1,
                at: atMs,
                kind: "separator",
                text: stamp,
                localID: "separator-\(disconnectSeq)-\(stamp)",
                disconnectAt: disconnected
            ),
            at: insertAt
        )
        if let serverMs { defaults.set(String(serverMs), forKey: scopedKey(StoreKey.shownDisconnectMs)) }
        clearDisconnectMarker()
        return next
    }

    private func disconnectMarkerNameMismatch() -> Bool {
        guard defaults.object(forKey: scopedKey(StoreKey.disconnectAt)) != nil else { return false }
        let heldName = defaults.string(forKey: scopedKey(StoreKey.disconnectName)) ?? ""
        let currentName = character ?? name
        return heldName.isEmpty == false && namesEqual(heldName, currentName) == false
    }

    /// Past the cap, drop the oldest server lines in one chunk down to about
    /// `transcriptTrimFloor`. One line at a time changes the first row id on
    /// every append, and the text view then reparses the whole scrollback.
    /// Separators are not server lines; they stay, in order. Line text is not
    /// rewritten. Fewer than `drop` server lines means every server line goes
    /// and whatever separators remain stay, same as the old one-by-one walk.
    private func trimmed(_ source: [LineDTO]) -> [LineDTO] {
        guard source.count > Self.transcriptCap else { return source }
        let drop = source.count - Self.transcriptTrimFloor
        var skipped = 0
        var kept: [LineDTO] = []
        kept.reserveCapacity(min(source.count, Self.transcriptTrimFloor))
        for line in source {
            if skipped < drop, line.isServerLine {
                skipped += 1
                continue
            }
            kept.append(line)
        }
        return kept
    }

    private func shouldShow(_ line: LineDTO) -> Bool {
        line.text.contains("Do you want text color") == false
    }

    private func isRaidControlLine(_ line: LineDTO) -> Bool {
        RaidHandoffPayload.isControlLine(line.text, kind: line.kind)
    }

    /// Non-live replays (login / since after resume from park) still open 3D raid mode
    /// when the handoff is fresh, so a token emitted on unpark is not missed before SSE opens.
    nonisolated static let raidHandoffLaunchWindowMs: Int64 = 60_000

    nonisolated static func shouldAcceptRaidHandoff(live: Bool, lineAtMs: Int64, nowMs: Int64) -> Bool {
        if live { return true }
        guard lineAtMs > 0 else { return false }
        let age = nowMs - lineAtMs
        return age <= raidHandoffLaunchWindowMs
    }

    private func noteRaidHandoff(_ line: LineDTO, live: Bool) {
        guard token != nil else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard Self.shouldAcceptRaidHandoff(live: live, lineAtMs: line.at, nowMs: nowMs) else { return }
        guard let payload = RaidHandoffPayload.parse(line: line.text) else { return }
        pendingRaidHandoff = payload
    }

    /// `You login <Name> into the game.` and `You reconnect <Name> into the game.`
    /// The game sends `<Name>` as the stored spelling. A leading color or reset
    /// can sit on that line because the previous text was colored. The line is
    /// shown unchanged. Only the name bar and the picker use the captured spelling.
    ///
    /// The IM server publishes a quiet partial as its own line, then the rest.
    /// A chunk that is still a prefix of the sentence is held, and the next
    /// chunk of the same character can finish it. Held text is never written
    /// back into the transcript. A newline, a blank line, or another character
    /// ends the hold.
    private func noteCanonicalName(_ raw: String) {
        let owner = character.map { characterKey($0) } ?? ""
        if owner != canonicalCarryOwner {
            canonicalCarry = ""
            canonicalCarryOwner = owner
        }
        guard owner.isEmpty == false else { return }
        let normalized = raw.replacingOccurrences(of: "\r", with: "")
        var parts = normalized.split(
            omittingEmptySubsequences: false,
            whereSeparator: \.isNewline
        ).map(String.init)
        let ended = normalized.hasSuffix("\n")
        if ended, parts.last?.isEmpty == true {
            parts.removeLast()
        }
        if parts.isEmpty {
            canonicalCarry = ""
            return
        }
        for index in parts.indices {
            let open = ended == false && index == parts.count - 1
            acceptCanonicalPiece(parts[index], open: open, canContinue: index == 0)
        }
    }

    private func acceptCanonicalPiece(_ piece: String, open: Bool, canContinue: Bool) {
        let visiblePiece = Self.plainForCanonicalMatch(piece)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if visiblePiece.isEmpty {
            canonicalCarry = ""
            return
        }
        if canContinue, canonicalCarry.isEmpty == false {
            let combinedRaw = canonicalCarry + piece
            let combined = Self.plainForCanonicalMatch(combinedRaw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let name = Self.canonicalName(in: combined) {
                learnDisplayName(name)
                canonicalCarry = ""
                return
            }
            if open, Self.isIncompleteCanonical(Self.plainForCanonicalMatch(combinedRaw)) {
                canonicalCarry = combinedRaw
                return
            }
            canonicalCarry = ""
        }
        if let name = Self.canonicalName(in: visiblePiece) {
            learnDisplayName(name)
            canonicalCarry = ""
            return
        }
        if open, Self.isIncompleteCanonical(Self.plainForCanonicalMatch(piece)) {
            canonicalCarry = piece
            return
        }
        canonicalCarry = ""
    }

    /// Takes `captured` when it is this session's character, ignoring case.
    /// A login `character` never calls this, so it cannot replace a spelling
    /// the game already sent unless that login name differs by more than case
    /// (it is then a different character, with its own entry).
    private func learnDisplayName(_ captured: String) {
        guard let owner = character, owner.isEmpty == false, namesEqual(owner, captured) else { return }
        let key = characterKey(owner)
        guard displayNames[key] != captured else { return }
        var next = displayNames
        next[key] = captured
        displayNames = next
        persistDisplayNames()
    }

    private func loadDisplayNames() {
        guard let stored = defaults.dictionary(forKey: RosterKey.displayNames) else {
            displayNames = [:]
            return
        }
        var names: [String: String] = [:]
        for (key, value) in stored {
            guard let spelling = value as? String else { continue }
            let slug = characterKey(key)
            let trimmed = spelling.trimmingCharacters(in: .whitespacesAndNewlines)
            guard slug.isEmpty == false, trimmed.isEmpty == false, namesEqual(slug, trimmed) else { continue }
            names[slug] = trimmed
        }
        displayNames = names
    }

    private func persistDisplayNames() {
        if displayNames.isEmpty {
            defaults.removeObject(forKey: RosterKey.displayNames)
        } else {
            defaults.set(displayNames, forKey: RosterKey.displayNames)
        }
    }

    /// Whole line, after ANSI/CSI and carriage returns are gone and the
    /// ends are trimmed. `login` and `reconnect` are matched in that case.
    private static func canonicalName(in line: String) -> String? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = canonicalNameExpression.firstMatch(in: line, options: [], range: range),
              match.numberOfRanges >= 3,
              let nameRange = Range(match.range(at: 2), in: line) else { return nil }
        let name = String(line[nameRange])
        return name.isEmpty ? nil : name
    }

    /// `text` still has its trailing spaces. A shorter prefix is held only
    /// once it can no longer be some other `You ...` line (`You l` / `You r`).
    private static func isIncompleteCanonical(_ plain: String) -> Bool {
        let text = String(plain.drop(while: { $0 == " " || $0 == "\t" }))
        if text.isEmpty || text.contains(where: \.isNewline) { return false }
        let suffix = " into the game."
        for head in ["You login ", "You reconnect "] {
            if head.hasPrefix(text) {
                return text.hasPrefix(String(head.prefix(5)))
            }
            guard text.hasPrefix(head) else { continue }
            let rest = text.dropFirst(head.count)
            if rest.isEmpty { return true }
            if let space = rest.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                if rest[..<space].isEmpty { return false }
                let tail = rest[space...]
                return suffix.hasPrefix(String(tail)) && tail.count < suffix.count
            }
            return rest.contains(where: \.isWhitespace) == false
        }
        return false
    }

    private static let canonicalNameExpression: NSRegularExpression = {
        let pattern = #"^You (login|reconnect) (\S+) into the game\.$"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    /// ANSI/CSI sequences and carriage returns removed. Other characters,
    /// including newlines, stay in order. An unfinished sequence at the end
    /// is dropped so a split color code does not hide the words in front of it.
    private static func plainForCanonicalMatch(_ raw: String) -> String {
        var out = ""
        var index = raw.startIndex
        while index < raw.endIndex {
            let character = raw[index]
            if character == "\r" {
                index = raw.index(after: index)
                continue
            }
            if character == "\u{001B}" || character == "\u{009B}" {
                if let end = endOfAnsi(raw, from: index) {
                    index = end
                    continue
                }
            }
            out.append(character)
            index = raw.index(after: index)
        }
        return out
    }

    /// Index just after an ANSI/CSI sequence, or the end when the sequence
    /// runs off the string. Nil when `start` is not one.
    private static func endOfAnsi(_ raw: String, from start: String.Index) -> String.Index? {
        let introducer = raw[start]
        var index = raw.index(after: start)
        if introducer == "\u{009B}" {
            return endOfCSI(raw, from: index)
        }
        guard introducer == "\u{001B}" else { return nil }
        guard index < raw.endIndex else { return raw.endIndex }
        let kind = raw[index]
        index = raw.index(after: index)
        if kind == "[" {
            return endOfCSI(raw, from: index)
        }
        if kind == "]" || kind == "P" || kind == "^" || kind == "_" || kind == "X" {
            return endOfTerminatedString(raw, from: index)
        }
        if kind >= " " && kind <= "/" {
            while index < raw.endIndex {
                let byte = raw[index]
                let next = raw.index(after: index)
                index = next
                if byte >= "0" && byte <= "~" { return index }
                if byte < " " || byte > "/" { return nil }
            }
            return raw.endIndex
        }
        return index
    }

    private static func endOfCSI(_ raw: String, from start: String.Index) -> String.Index? {
        var index = start
        while index < raw.endIndex {
            let byte = raw[index]
            let next = raw.index(after: index)
            if byte >= "@" && byte <= "~" { return next }
            if byte >= " " && byte <= "?" {
                index = next
                continue
            }
            return nil
        }
        return raw.endIndex
    }

    private static func endOfTerminatedString(_ raw: String, from start: String.Index) -> String.Index? {
        var index = start
        while index < raw.endIndex {
            let byte = raw[index]
            let next = raw.index(after: index)
            if byte == "\u{0007}" || byte == "\u{009C}" { return next }
            if byte == "\u{001B}" {
                guard next < raw.endIndex else { return raw.endIndex }
                if raw[next] == "\\" { return raw.index(after: next) }
                return nil
            }
            index = next
        }
        return raw.endIndex
    }

    /// Drops the carried SGR. The next replace walks every raw line again.
    private func resetColourCarry() {
        colourCarry = .initial
        if colourStarts.isEmpty == false {
            colourStarts = [:]
        }
    }

    /// Advances through `raw` even when that line is not shown. A visible row
    /// records the SGR at the start of its text. The stored bytes are not changed.
    private func absorbColour(raw: LineDTO, shown: LineDTO?) {
        let start = colourCarry
        colourCarry = Ansi.endingState(parsing: raw.text, starting: start)
        guard let shown, shown.isServerLine else { return }
        colourStarts[shown.id] = start
    }

    /// Forgets starts for rows the cap dropped. Surviving rows keep the start
    /// they were given, which already includes prompts that were not shown.
    private func pruneColourStarts(to lines: [LineDTO]) {
        guard colourStarts.isEmpty == false else { return }
        var used = Set<String>()
        used.reserveCapacity(lines.count)
        for line in lines where line.isServerLine {
            used.insert(line.id)
        }
        guard used.count != colourStarts.count else { return }
        colourStarts = colourStarts.filter { used.contains($0.key) }
    }

    /// Drops the color question and, while Show HMV in scrollback is off, a
    /// line that is only an HMV prompt. A prompt fused with other text keeps
    /// that text, including when the count is negative. The newest prompt in
    /// the batch is remembered for the header either way. With the switch on,
    /// the prompt stays in the line, and a newline is inserted after it when
    /// more text shares that line. Lines already stored are not rewritten.
    /// `live` is false while replacing a buffer, so an old death or experience
    /// line in that buffer does not flash. `adoptDeath` is false for a login,
    /// resume, or full-buffer replay. Those lines must not put DEAD back on
    /// the header.
    private func presentable(_ line: LineDTO, live: Bool, adoptDeath: Bool = true) -> LineDTO? {
        if isRaidControlLine(line) { return nil }
        guard shouldShow(line) else { return nil }
        let stripped = HMVPrompt.strip(line.text)
        let announced = HMVPrompt.announcedAlarm(line.text)
        if line.seq >= headerSeq {
            if let found = stripped.vitals {
                // Stun and incapacitated merge onto the prompt first. A dead
                // prompt from a login or resume backlog is then dropped, and a
                // living prompt replaces every count, including an old DEAD.
                let merged = mergingDowned(found, announced: announced)
                if let header = adoptingHeaderPrompt(merged, adoptDeath: adoptDeath) {
                    acceptHeader(from: line, header)
                    if header.isDead {
                        noteLiveDeathAdopted()
                    }
                } else {
                    acceptHeader(from: line, nil)
                }
            } else if let announced, var base = pendingVitals ?? vitals, base.isDead == false {
                base.condition = announced
                acceptHeader(from: line, base)
            }
        }
        noteDeath(on: line, live: live, prompt: stripped.vitals, adoptDeath: adoptDeath)
        noteProgress(stripped.text, live: live)
        if showsHMVInScrollback, stripped.vitals != nil {
            if stripped.text.isEmpty { return line }
            let shown = Self.keepingPrompt(line.text)
            if shown == line.text { return line }
            return LineDTO(seq: line.seq, at: line.at, kind: line.kind, text: shown)
        }
        guard stripped.text.isEmpty == false else { return nil }
        guard stripped.text != line.text else { return line }
        return LineDTO(seq: line.seq, at: line.at, kind: line.kind, text: stripped.text)
    }

    /// The compass reads this. Off, it is the line that will be shown, which
    /// already has the prompt removed. On, the stored line keeps the prompt,
    /// so the listing is taken from the stripped text instead.
    private func textForExitScan(_ line: LineDTO, shown: LineDTO) -> String {
        guard showsHMVInScrollback else { return shown.text }
        return HMVPrompt.strip(line.text).text
    }

    /// Missing key is off. Reading it does not create the key.
    private var showsHMVInScrollback: Bool {
        let key = CharacterPreferenceScope.storageKey(CharacterMenuSwitch.showHMVInScrollback)
        guard defaults.object(forKey: key) != nil else { return false }
        return defaults.bool(forKey: key)
    }

    /// The line with each HMV prompt left in place. A prompt at the end of the
    /// line, or one already followed by a newline, is not given a second break.
    /// Text that shares the prompt's line starts after a newline. Spaces, tabs,
    /// a bare carriage return, and colour codes between `>` and that text stay
    /// where they were. Nothing else is rewritten.
    private static func keepingPrompt(_ raw: String) -> String {
        let (plain, map) = promptPlainMap(raw)
        guard plain.isEmpty == false else { return raw }
        let ns = plain as NSString
        let matches = hmvPromptExpression.matches(in: plain, range: NSRange(location: 0, length: ns.length))
        guard matches.isEmpty == false else { return raw }
        var breaks: [String.Index] = []
        for match in matches {
            guard let whole = Range(match.range, in: plain) else { continue }
            let end = plain.distance(from: plain.startIndex, to: whole.upperBound)
            guard end > 0, end <= map.count else { continue }
            let afterPrompt = raw.index(after: map[end - 1])
            guard let breakAt = followingTextStart(after: afterPrompt, in: raw) else { continue }
            breaks.append(breakAt)
        }
        guard breaks.isEmpty == false else { return raw }
        var text = ""
        var cursor = raw.startIndex
        for point in breaks {
            guard point >= cursor, point <= raw.endIndex else { continue }
            text.append(contentsOf: raw[cursor..<point])
            text.append("\n")
            cursor = point
        }
        if cursor < raw.endIndex {
            text.append(contentsOf: raw[cursor...])
        }
        return text
    }

    /// Where the text after a prompt begins, when that text is still on the
    /// prompt's line. Nil when a newline already separates them, or when the
    /// line ends at the prompt.
    private static func followingTextStart(after start: String.Index, in raw: String) -> String.Index? {
        var index = start
        while index < raw.endIndex {
            let character = raw[index]
            if character == " " || character == "\t" || character == "\r" {
                index = raw.index(after: index)
                continue
            }
            if let afterCode = endOfPromptColor(raw, from: index) {
                index = afterCode
                continue
            }
            if character.isNewline { return nil }
            return index
        }
        return nil
    }

    /// CSI after `>`, skipped the same way the prompt strip leaves a reset in
    /// place. Nil when `index` is not that sequence.
    private static func endOfPromptColor(_ raw: String, from index: String.Index) -> String.Index? {
        guard raw[index] == "\u{001B}" else { return nil }
        let bracket = raw.index(after: index)
        guard bracket < raw.endIndex, raw[bracket] == "[" else { return nil }
        var cursor = raw.index(after: bracket)
        while cursor < raw.endIndex {
            let character = raw[cursor]
            cursor = raw.index(after: cursor)
            if character.isLetter { return cursor }
        }
        return cursor
    }

    /// Plain text plus the original index of each plain character. CSI is
    /// skipped, matching the scan `HMVPrompt.strip` uses to find a prompt.
    private static func promptPlainMap(_ raw: String) -> (String, [String.Index]) {
        var plain = ""
        var map: [String.Index] = []
        var index = raw.startIndex
        while index < raw.endIndex {
            let next = raw.index(after: index)
            if raw[index] == "\u{001B}", next < raw.endIndex, raw[next] == "[" {
                var cursor = raw.index(after: next)
                while cursor < raw.endIndex {
                    let character = raw[cursor]
                    cursor = raw.index(after: cursor)
                    if character.isLetter { break }
                }
                index = cursor
                continue
            }
            plain.append(raw[index])
            map.append(index)
            index = next
        }
        return (plain, map)
    }

    /// Same prompt `HMVPrompt.strip` removes, so the break lands on that prompt.
    private static let hmvPromptExpression: NSRegularExpression = {
        let pattern = #"<\s*(-?\d+)h\s+(-?\d+)m\s+(-?\d+)v([^<>]*)>"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    /// A prompt that is not dead replaces the header completely.
    /// Prior DEAD counts are not copied onto the new numbers.
    /// A condition that is not DEAD is kept as this prompt stated it
    /// (fighting, stun, incapacitated). A dead prompt is current only
    /// for a live batch. A login or resume backlog passes `adoptDeath: false`.
    private func adoptingHeaderPrompt(
        _ found: HMVPrompt.Vitals,
        adoptDeath: Bool
    ) -> HMVPrompt.Vitals? {
        if found.isDead {
            guard adoptDeath else { return nil }
            return found
        }
        return HMVPrompt.Vitals(
            hp: found.hp,
            mana: found.mana,
            moves: found.moves,
            condition: found.condition
        )
    }

    /// Takes this line as the header only when it is not older than the
    /// prompt already showing. Nil clears a backlog death without copying
    /// its counts forward, and only when that sentence is strictly newer
    /// than the prompt so `<2h 100m 94v>` is not thrown away.
    private func acceptHeader(from line: LineDTO, _ next: HMVPrompt.Vitals?) {
        if next == nil {
            guard line.seq > headerSeq else { return }
        } else {
            guard line.seq >= headerSeq else { return }
        }
        headerSeq = line.seq
        pendingVitals = next
    }

    /// Death is a header flag. The overlay waits until the batch commits, and
    /// the stored line is not rewritten. A login or resume backlog does not
    /// set the flag or start the overlay. A live line still does. A sentence
    /// older than the current prompt does not touch the header: that is how
    /// `<2h 100m 94v>` survives a catch-up that replays the death.
    private func noteDeath(
        on line: LineDTO,
        live: Bool,
        prompt: HMVPrompt.Vitals?,
        adoptDeath: Bool = true
    ) {
        if HMVPrompt.announcesDeath(line.text) {
            guard line.seq >= headerSeq else { return }
            if adoptDeath {
                if var base = pendingVitals ?? vitals, base.isDead == false {
                    base.condition = "DEAD"
                    acceptHeader(from: line, base)
                } else {
                    headerSeq = line.seq
                }
                noteLiveDeathAdopted()
                if live {
                    // Nilgiri-Raid #26: already flashed in the 3D raid view.
                    if RaidBannerLedger.shared.suppressIMDeath(line.text) == false {
                        liveDeathInBatch = true
                    }
                }
            } else {
                // The counts sitting with this sentence are the old death.
                // Do not keep them, and do not erase a newer prompt.
                acceptHeader(from: line, nil)
            }
            return
        }
        if live, adoptDeath, prompt?.isDead == true,
           RaidBannerLedger.shared.suppressIMPromptDeath() == false {
            liveDeathInBatch = true
        }
    }

    /// A live line, not a saved prompt or a backlog, confirmed DEAD.
    private func noteLiveDeathAdopted() {
        liveDeathEpoch += 1
        if reentryDepth > 0 {
            reentrySawLiveDeath = true
        }
    }

    /// Experience and level-up are overlays. The stored line is not rewritten.
    /// A replaced buffer passes `live: false`, so history does not flash.
    private func noteProgress(_ text: String, live: Bool) {
        guard live else { return }
        // Nilgiri-Raid #26: skip awards already flashed in the 3D raid view.
        liveProgress.append(contentsOf: RaidBannerLedger.shared.filterIMProgress(text))
    }

    private func commitProgress() {
        let notices = liveProgress
        liveProgress = []
        guard notices.isEmpty == false else { return }
        progressSerial += 1
        progressPulse = ProgressPulse.appending(id: progressSerial, messages: notices, to: progressPulse)
    }

    /// A stun or incapacitated sentence is not in the prompt. Keep that label
    /// on the latest counts until the prompt names another downed state, or
    /// hit points come back above zero. Fighting and a bare prompt keep the
    /// alarm. The newest sentence wins. The sentence stays in the transcript.
    private func mergingDowned(
        _ prompt: HMVPrompt.Vitals,
        announced: String?
    ) -> HMVPrompt.Vitals {
        if prompt.isDead { return prompt }
        if prompt.alarm != nil { return prompt }
        let prior = pendingVitals ?? vitals
        guard let label = announced ?? prior?.heldDownedLabel else { return prompt }
        if announced == nil, let prior, prompt.hp > prior.hp, prompt.hp > 0 {
            return prompt
        }
        var copy = prompt
        copy.condition = label
        return copy
    }

    private func pulseDeathBanner() {
        let now = Date()
        if let deathBannerAt, now.timeIntervalSince(deathBannerAt) < 2.5 {
            return
        }
        deathBannerAt = now
        deathBannerID += 1
    }

    private func commitVitals() {
        let died = liveDeathInBatch
        liveDeathInBatch = false
        if let found = pendingVitals {
            pendingVitals = nil
            // `found` is already the whole prompt. A living one does not
            // inherit a previous DEAD condition or the old negative count.
            let owner = character ?? name
            if vitals != found {
                vitals = found
                if owner.isEmpty == false {
                    defaults.set(found.stored, forKey: scopedKey(StoreKey.hmv))
                    defaults.set(owner, forKey: scopedKey(StoreKey.hmvName))
                }
            }
            // The bar is shared. The roster keeps this character's own copy.
            if owner.isEmpty == false {
                let key = characterKey(owner)
                if var slot = held[key] {
                    slot.vitals = found
                    slot.headerSeq = headerSeq
                    held[key] = slot
                }
            }
        }
        // Flash when this batch died and no later prompt shows them alive.
        // No header yet still counts: the sentence is the death.
        let stillDead = vitals?.isDead ?? true
        if died, stillDead {
            pulseDeathBanner()
        }
        commitProgress()
    }

    private func restoreVitals() {
        let owner = character ?? name
        guard owner.isEmpty == false else { return }
        if let found = savedVitals(for: owner) {
            vitals = found
            return
        }
        // Relaunch is not a live death. Drop the saved DEAD counts so the
        // bar does not keep `-9h DEAD` while wear commands have no prompt yet.
        // Stun and incapacitated still restore; those alarms are separate.
        guard let raw = defaults.string(forKey: scopedKey(StoreKey.hmv)),
              let heldName = defaults.string(forKey: scopedKey(StoreKey.hmvName)),
              namesEqual(heldName, owner),
              let found = HMVPrompt.Vitals.parse(raw),
              found.isDead else { return }
        defaults.removeObject(forKey: scopedKey(StoreKey.hmv))
        defaults.removeObject(forKey: scopedKey(StoreKey.hmvName))
    }

    /// Living prompt saved for `owner`. A stored DEAD is not current.
    private func savedVitals(for owner: String) -> HMVPrompt.Vitals? {
        guard owner.isEmpty == false,
              let raw = defaults.string(forKey: scopedKey(StoreKey.hmv, character: owner)),
              let heldName = defaults.string(forKey: scopedKey(StoreKey.hmvName, character: owner)),
              namesEqual(heldName, owner),
              let found = HMVPrompt.Vitals.parse(raw),
              found.isDead == false else { return nil }
        return found
    }

    /// Login, resume, or creation is about to apply its backlog.
    private func beginReentry() {
        if reentryDepth == 0 {
            reentrySawLiveDeath = false
        }
        reentryDepth += 1
    }

    /// The backlog has been applied. A DEAD header that this entry did not
    /// confirm live is dropped, counts included, before the next await paints.
    /// An overlapping attempt must finish too before the header is cleared.
    private func endReentry() {
        guard reentryDepth > 0 else { return }
        reentryDepth -= 1
        guard reentryDepth == 0 else { return }
        if reentrySawLiveDeath == false {
            clearStaleDeath()
        }
        reentrySawLiveDeath = false
        didApplyEntryBacklog = true
    }

    /// The attempt failed before a backlog was applied. Leave the header.
    private func cancelReentry() {
        guard reentryDepth > 0 else { return }
        reentryDepth -= 1
        guard reentryDepth == 0 else { return }
        reentrySawLiveDeath = false
    }

    /// Removes a DEAD header and its saved copy. A living prompt is kept.
    private func clearStaleDeath() {
        guard vitals?.isDead == true else { return }
        vitals = nil
        pendingVitals = nil
        defaults.removeObject(forKey: scopedKey(StoreKey.hmv))
        defaults.removeObject(forKey: scopedKey(StoreKey.hmvName))
    }

    /// Another character's saved prompt is not this header.
    /// `next` is the login echo. It is not copied onto a canonical spelling.
    /// A learned name stays when this echo differs only by case. A different
    /// name is another character and is shown from its own spelling.
    /// The on-screen counts follow that character. The previous character's
    /// seq gate is dropped so this session's prompts are not ignored.
    private func adoptCharacter(_ next: String?) {
        let previous = character
        canonicalCarry = ""
        canonicalCarryOwner = next.map { characterKey($0) } ?? ""
        CharacterPreferenceScope.adopt(next)
        character = next
        guard let next, next.isEmpty == false else { return }
        if let previous, namesEqual(previous, next) == false {
            restoreHeader(for: next)
            return
        }
        guard let heldName = defaults.string(forKey: scopedKey(StoreKey.hmvName)),
              namesEqual(heldName, next) == false else { return }
        vitals = nil
        headerSeq = 0
        defaults.removeObject(forKey: scopedKey(StoreKey.hmv))
        defaults.removeObject(forKey: scopedKey(StoreKey.hmvName))
    }

    /// The on-screen character has a bearer, or no longer does. Action slots
    /// pull `/prefs` from this and drop a response when the bearer is cleared.
    private func notePrefsSession() {
        guard let token, token.isEmpty == false,
              let sessionId, sessionId.isEmpty == false,
              let character, character.isEmpty == false else {
            CharacterPrefsSession.clear()
            return
        }
        CharacterPrefsSession.publish(
            character: character,
            sessionId: sessionId,
            token: token,
            baseURL: serverURL
        )
    }

    /// Shows `owner`'s own prompt, or clears the bar. `headerSeq` goes back to
    /// zero so a line number from the character who just left cannot reject
    /// this character's `<30h 100m 97v>`.
    private func restoreHeader(for owner: String) {
        pendingVitals = nil
        liveDeathInBatch = false
        headerSeq = 0
        if let stored = held[characterKey(owner)]?.vitals, stored.isDead == false {
            vitals = stored
            return
        }
        vitals = savedVitals(for: owner)
    }

    @discardableResult
    private func post(_ action: String, _ body: [String: Any]) async throws -> Data {
        guard let sessionId, let token else {
            throw HTTPFailure(status: 0, message: "No session to update.")
        }
        return try await post(action, body, sessionId: sessionId, bearer: token)
    }

    @discardableResult
    private func post(
        _ action: String,
        _ body: [String: Any],
        sessionId: String,
        bearer: String
    ) async throws -> Data {
        guard let requestURL = sessionURL(action, sessionId: sessionId) else {
            throw HTTPFailure(status: 0, message: "No session to update.")
        }
        var req = URLRequest(url: requestURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw HTTPFailure(status: 0, message: "No response from the IM server.")
        }
        guard (200...299).contains(http.statusCode) else {
            let object = jsonObject(data)
            let error = (object?["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let serverMessage = (object?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (error?.isEmpty == false ? error : nil) ?? "Request failed (\(http.statusCode))"
            throw HTTPFailure(
                status: http.statusCode,
                message: message,
                serverMessage: (serverMessage?.isEmpty == false) ? serverMessage : nil
            )
        }
        return data
    }

    /// `/input`. A `409` `not_connected` or a legacy `500` `not connected` drops
    /// the command bar and shows the reconnect banner. It does not log in.
    private func postInput(_ text: String) async throws -> Data {
        do {
            return try await post("/input", ["text": text])
        } catch {
            guard noteNotConnected(error) else { throw error }
            stopLive()
            throw NotConnected()
        }
    }

    /// `409` `not_connected`, or a legacy `500` whose error says `not connected`.
    /// Nil for every other failure, including a device-limit 409.
    private func notConnectedFailure(_ error: Error) -> HTTPFailure? {
        guard let failure = error as? HTTPFailure else { return nil }
        let code = failure.message.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = code.lowercased()
        let mentions = folded == "not_connected" || folded.contains("not connected")
        // 409 is `not_connected`. Legacy servers use 500 and the words "not connected".
        let modern = failure.status == 409 && mentions
        let legacy = failure.status == 500 && mentions
        guard modern || legacy else { return nil }
        return failure
    }

    /// True when this refusal means the MUD socket is gone. The transcript is not changed.
    private func noteNotConnected(_ error: Error) -> Bool {
        guard let failure = notConnectedFailure(error) else { return false }
        markDetached(reason: bannerReason(failure.serverMessage) ?? "Not connected to the game.")
        return true
    }

    /// `event: disconnected` on the live stream. Inserts the gap row the since
    /// path already uses, then stops polling. Game lines are not rewritten.
    /// Reconnect opens the login screen; this does not enter the game.
    private func noteStreamDisconnected(_ payload: String) {
        var reason: String?
        var disconnectedAt: Int64?
        if let data = payload.data(using: .utf8), let object = jsonObject(data) {
            reason = bannerReason(object["message"] as? String)
            disconnectedAt = jsonEpochMillis(object["disconnectedAt"])
        }
        if disconnectedAt == nil {
            noteDisconnect()
        }
        if lines.isEmpty == false {
            let next = applyingDisconnectSeparator(
                lines,
                seenSeq: lastSeq,
                serverDisconnectedAt: disconnectedAt
            )
            publishLines(next, animatedScroll: false)
        }
        markDetached(reason: reason)
        stopLive()
    }

    /// Where a login or since body left the character when `menu` and `state` are absent.
    private enum MenuWhenAbsent {
        /// Fresh login and finished creation stop on the welcome menu.
        case menu
        /// Linkdead reattach is already in the game.
        case playing
        /// Since and stream comments only move the flag when they send one.
        case keep
    }

    private func arrivalAnnouncement(_ character: String, resumed: Bool?) -> String {
        if atMenu {
            return "At the menu as \(character)."
        }
        if resumed == true {
            return "Resumed \(character)."
        }
        return "Playing as \(character)"
    }

    /// `menu` wins when both fields arrive. `state` is `menu` or `playing`.
    private func applyArrivedMenu(menu: Bool?, state: String?, whenAbsent: MenuWhenAbsent) {
        let wasMenu = atMenu
        if let menu {
            atMenu = menu
        } else if let state {
            switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "menu":
                atMenu = true
            case "playing":
                atMenu = false
            default:
                applyAbsentMenu(whenAbsent)
            }
        } else {
            applyAbsentMenu(whenAbsent)
        }
        noteMenuTransition(wasMenu: wasMenu)
    }

    private func applyAbsentMenu(_ whenAbsent: MenuWhenAbsent) {
        switch whenAbsent {
        case .menu:
            atMenu = true
        case .playing:
            atMenu = false
        case .keep:
            break
        }
    }

    /// Where a login left the character when `menu` and `state` were not sent.
    /// Only the lines this login returned are read. The pre-reboot scrollback
    /// still has in-game prompts, and those must not count as "already playing".
    /// Nothing here is written back into the transcript.
    private func menuFallback(
        loginLines: [LineDTO]?,
        wasDetached: Bool,
        resumed: Bool?
    ) -> MenuWhenAbsent {
        if let inferred = inferredMenu(from: loginLines ?? []) {
            return inferred
        }
        // A detached reconnect with no flags is the combined restart: the
        // welcome menu, not the in-game command bar.
        if wasDetached {
            return .menu
        }
        return resumed == true ? .playing : .menu
    }

    /// Last matching line in the tail wins. Nil when the tail does not say.
    /// `Make your choice:` is the welcome menu. A prompt or the login echo
    /// after that is in the game.
    private func inferredMenu(from source: [LineDTO]) -> MenuWhenAbsent? {
        let tail = source.compactMap { line -> String? in
            let plain = Ansi.plain(line.text).trimmingCharacters(in: .whitespacesAndNewlines)
            return plain.isEmpty ? nil : plain
        }
        guard tail.isEmpty == false else { return nil }
        var decision: MenuWhenAbsent?
        for line in tail {
            if line.range(of: "make your choice", options: .caseInsensitive) != nil {
                decision = .menu
                continue
            }
            if line.range(of: "into the game.", options: .caseInsensitive) != nil {
                decision = .playing
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            if Self.playingPromptExpression.firstMatch(in: line, options: [], range: range) != nil {
                decision = .playing
            }
        }
        return decision
    }

    private static let playingPromptExpression: NSRegularExpression = {
        try! NSRegularExpression(pattern: #"<\s*-?\d+h\s+-?\d+m\s+-?\d+v"#)
    }()

    /// Entering the menu remembers which live death had already happened.
    /// Leaving it drops a DEAD header from before the menu unless a live
    /// line has said dead again since the menu was shown.
    private func noteMenuTransition(wasMenu: Bool) {
        if atMenu && wasMenu == false {
            menuDeathEpoch = liveDeathEpoch
        }
        if wasMenu && atMenu == false && liveDeathEpoch == menuDeathEpoch {
            clearStaleDeath()
        }
    }

    /// SSE comment `: {"menu":true|false}`. Anything else is ignored.
    /// The comment is not game text and is never written into the transcript.
    /// True when a menu flag was applied, which only happens on a live stream.
    @discardableResult
    private func applyMenuComment(_ line: String) -> Bool {
        let payload = line.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        guard let data = String(payload).data(using: .utf8),
              let object = jsonObject(data) else { return false }
        let menu = boolValue(object, "menu")
        let state = object["state"] as? String
        guard menu != nil || (state?.isEmpty == false) else { return false }
        applyArrivedMenu(menu: menu, state: state, whenAbsent: .keep)
        return true
    }

    private func noteMenuFlag(_ data: Data) {
        guard let object = jsonObject(data) else { return }
        applyArrivedMenu(
            menu: boolValue(object, "menu"),
            state: object["state"] as? String,
            whenAbsent: .keep
        )
    }

    private func responseClosed(_ data: Data) -> Bool {
        guard let object = jsonObject(data) else { return false }
        return boolValue(object, "closed") == true
    }

    /// JSON booleans only. A numeric 0 or 1 is not a menu flag.
    private func boolValue(_ object: [String: Any], _ key: String) -> Bool? {
        guard let value = object[key] else { return nil }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        if let raw = value as? String {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        }
        return nil
    }

    /// 400, 409, 502, and 504 stay short. The game's own sentence arrives as 200 `error`.
    private func passwordFailureMessage(status: Int, serverMessage: String) -> String {
        switch status {
        case 400:
            return "Enter the current and new password."
        case 409:
            if serverMessage.compare("busy", options: .caseInsensitive) == .orderedSame {
                return "Busy. Try again."
            }
            return "Not at the menu."
        case 502:
            return "The game connection dropped."
        case 504:
            return "The game did not answer."
        default:
            return "Could not change the password."
        }
    }

    private static let deleteMenuItem = "3) Delete this character."
    private static let immortalSentence = "Immortals cannot self-delete."
    private static let deletePrompt1 = "Enter your current password to confirm deletion:"
    private static let deletePrompt2 = "Re-enter your current password to permanently delete this character:"
    private static let badPasswordSentence = "That password is incorrect."
    private static let deleteCancelledSentence = "Character deletion cancelled."
    private static let deletedSentence = "Your character has been permanently deleted. Good-bye!"
    private static let deletedCharacterSentence = "That character can no longer be used."

    private enum CharacterDeletePhase {
        case afterChoice
        case afterFirstPassword
        case afterSecondPassword
    }

    private enum CharacterDeleteSignal {
        case prompt1
        case prompt2
        case immortal(String)
        case cancelled(String)
        case deleted
        case closed
        case timeout
    }

    /// New menu lines since `seq`, ANSI removed, joined for matching.
    /// The transcript lines themselves are not edited.
    private func characterDeletePlain(after seq: Int64) -> String {
        lines.lazy
            .filter { $0.isServerLine && $0.seq > seq }
            .map { Ansi.plain($0.text) }
            .joined(separator: "\n")
    }

    private func characterDeleteCancelledCopy(_ plain: String) -> String {
        var parts: [String] = []
        if plain.contains(Self.badPasswordSentence) {
            parts.append(Self.badPasswordSentence)
        }
        if plain.contains(Self.deleteCancelledSentence) {
            parts.append(Self.deleteCancelledSentence)
        }
        if parts.isEmpty {
            return Self.deleteCancelledSentence
        }
        return parts.joined(separator: "\n")
    }

    private func characterDeleteSignal(
        after seq: Int64,
        phase: CharacterDeletePhase
    ) -> CharacterDeleteSignal? {
        let plain = characterDeletePlain(after: seq)
        if plain.contains(Self.deletedSentence) {
            return .deleted
        }
        if plain.contains(Self.immortalSentence) {
            return .immortal(Self.immortalSentence)
        }
        let cancelled = plain.contains(Self.deleteCancelledSentence)
            || (plain.contains(Self.badPasswordSentence) && plain.contains("Make your choice:"))
        if cancelled {
            return .cancelled(characterDeleteCancelledCopy(plain))
        }
        switch phase {
        case .afterChoice:
            if plain.contains(Self.deletePrompt1) {
                return .prompt1
            }
        case .afterFirstPassword:
            if plain.contains(Self.deletePrompt2) {
                return .prompt2
            }
        case .afterSecondPassword:
            break
        }
        return nil
    }

    private func awaitCharacterDeleteSignal(
        after seq: Int64,
        phase: CharacterDeletePhase
    ) async -> CharacterDeleteSignal {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if token == nil || sessionId == nil {
                return .closed
            }
            if let signal = characterDeleteSignal(after: seq, phase: phase) {
                return signal
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if token == nil || sessionId == nil {
            return .closed
        }
        return .timeout
    }

    /// The game reprints the menu after an immortal refusal or a cancelled delete.
    private func awaitMenuAfterDelete() async {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if atMenu || token == nil {
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Success sentence. Close the IM session, then drop this character the
    /// way Unlink does. A second call, including one from a late close, does nothing.
    private func finishDeletedCharacter() async {
        guard characterDeleteSettled == false else { return }
        characterDeleteSettled = true
        characterDeleted = true
        stopLive()
        if token != nil, sessionId != nil {
            _ = try? await post("/close", [:])
        }
        await retireActiveCharacter(statusMessage: Self.deletedSentence)
        if characterPickerPresented {
            status = Self.deletedSentence
        }
        characterDeleteSettled = false
        characterDeleted = false
    }

    /// Login or creation copy for a tombstoned name. Nil when this body is not that refusal.
    /// The creation `message` is kept as the server sent it. A longer login error
    /// that only mentions the sentence is shown as the sentence.
    private func deletedCharacterSentence(in data: Data) -> String? {
        guard let object = jsonObject(data) else { return nil }
        let message = (object["message"] as? String) ?? ""
        let plainMessage = Ansi.plain(message).trimmingCharacters(in: .whitespacesAndNewlines)
        if plainMessage.contains(Self.deletedCharacterSentence) {
            return plainMessage
        }
        let error = (object["error"] as? String) ?? ""
        if Ansi.plain(error).contains(Self.deletedCharacterSentence) {
            return Self.deletedCharacterSentence
        }
        return nil
    }

    /// Menu quit, or park while the menu is up (`{"closed":true}`).
    /// Only this character is logged out. Anyone else stays connected.
    /// Quit always returns to the name and password screen.
    private func finishMenuUnlink() async {
        menuExit = false
        await retireActiveCharacter(
            statusMessage: "Unlinked. The MUD session is closed.",
            toLoginScreen: true
        )
    }

    /// Playing sessions still reattach. A close while the menu is up, or a quit
    /// that already dropped the menu flag, stays on the login screen.
    /// A delete in flight owns the close: success unlinks, anything else waits.
    private func handleClosedSession() async {
        if characterDeleteSettled || characterDeleted {
            await finishDeletedCharacter()
            return
        }
        if characterDeleteActive {
            return
        }
        if atMenu || menuExit {
            await finishMenuUnlink()
            return
        }
        await dropClosedSession()
    }

    /// True when the caller must stop. Menu rejects do not log in again.
    private func handleRejectedSession(thenLogin: Bool) async -> Bool {
        if characterDeleteSettled || characterDeleted {
            await finishDeletedCharacter()
            return true
        }
        if characterDeleteActive {
            return true
        }
        if atMenu || menuExit {
            await finishMenuUnlink()
            return true
        }
        forgetActiveToken()
        if thenLogin {
            // Launch and the poll stop here. Do not log in, and do not open
            // whoever else is still saved.
            await showRemainingOrLogin(statusMessage: "That character's session ended.")
            return true
        }
        // Explicit Log in falls through to a password login. The picker stays down.
        return false
    }

    private func zeroLocalBadge() {
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        if #available(iOS 16.0, *) {
            center.setBadgeCount(0)
        } else {
            UIApplication.shared.applicationIconBadgeNumber = 0
        }
    }

    private func sessionURL(_ suffix: String, sessionId id: String? = nil) -> URL? {
        let resolved = id ?? sessionId
        guard let resolved, resolved.isEmpty == false else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let escaped = resolved.addingPercentEncoding(withAllowedCharacters: allowed) ?? resolved
        return url("/v1/sessions/\(escaped)\(suffix)")
    }

    private func url(_ path: String) -> URL {
        URL(string: normalized(serverURL) + path)!
    }

    private func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func nameMatchesHeld() -> Bool {
        if savedName.isEmpty == false && namesEqual(name, savedName) { return true }
        if let character, namesEqual(name, character) { return true }
        return false
    }

    private func namesEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: .caseInsensitive) == .orderedSame
    }

    private var inForeground: Bool {
        UIApplication.shared.applicationState != .background
    }

    private func failureMessage(_ error: Error) -> String {
        if let http = error as? HTTPFailure {
            return http.message
        }
        return error.localizedDescription
    }

    private enum CreatePhase {
        case start
        case answer
    }

    /// `POST /v1/create` and `POST /v1/create/{cid}/answer`.
    /// A body with `token` is the login body and starts the normal session.
    /// Answer 404, or a status of aborted/closed, returns to login with the message.
    /// Other create errors stay on the form or on the current step.
    private func handleCreateHTTP(
        _ http: (status: Int, data: Data),
        phase: CreatePhase,
        generation: Int
    ) async {
        guard generation == createGeneration else { return }
        if Self.isDeviceLimit(http.data) {
            presentCreateFailure(Self.deviceFullMessage, phase: phase)
            return
        }
        let object = jsonObject(http.data) ?? [:]
        if phase == .answer, http.status == 404 || http.status == 410 {
            returnToLogin(errorText(from: http.data, status: http.status))
            return
        }
        // A login body wins over an ended flag. Final success is the normal session.
        if object["token"] is String,
           let login = try? JSONDecoder().decode(LoginResponse.self, from: http.data) {
            guard generation == createGeneration else { return }
            await enterCreatedSession(login)
            return
        }
        if phase == .answer, let ended = creationEndedMessage(object) {
            returnToLogin(ended)
            return
        }
        if let step = decodeCreateStep(in: object) {
            if phase == .start {
                guard let cid = stringField(object, "cid") else {
                    createError = (200...299).contains(http.status)
                        ? "Character creation returned an unexpected response."
                        : errorText(from: http.data, status: http.status)
                    return
                }
                setCreateCID(cid)
                createGreeting = greetingText(object["greeting"]) ?? ""
                publishCreateStep(step, in: object)
                createError = nil
                return
            }
            if let cid = stringField(object, "cid") {
                setCreateCID(cid)
            }
            if let g = greetingText(object["greeting"]) {
                createGreeting = g
            }
            publishCreateStep(step, in: object)
            return
        }
        let message = errorText(from: http.data, status: http.status)
        // Abort is the raw code. The sentence shown above may already be the
        // server's message, which is not the word "aborted" or "closed".
        if phase == .answer, isAbortError(rawCreationError(http.data)) {
            returnToLogin(message)
            return
        }
        presentCreateFailure(message, phase: phase)
    }

    /// Same session start as a successful login: Keychain token and session id,
    /// then since polling. The previous character's disconnect gap is not reused.
    private func enterCreatedSession(_ login: LoginResponse) async {
        let keptPassword = createPassword
        let keptName = createName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Clear the id before the wizard view leaves, so its disappear hook does not DELETE.
        setCreateCID(nil)
        let nextCharacter = login.character.isEmpty ? keptName : login.character
        let switching = character != nil && namesEqual(character ?? "", nextCharacter) == false
        if switching {
            snapshotActive()
            stopLive()
            lastSeq = 0
            lines = []
        }
        creating = false
        createGreeting = nil
        createStep = nil
        resetCreateLog()
        createPassword = nil
        createError = nil
        createBusy = false
        characterMissing = false
        clearCreationSnapshot()
        assignNameFromApp(nextCharacter)
        if let keptPassword, keptPassword.isEmpty == false {
            password = keptPassword
        }
        didAutoLogin = true
        clearDetached()
        createdUnbound = login.deviceBound != true
        noteDeviceCounts(bound: login.deviceBound, count: login.deviceCount, limit: login.deviceLimit)
        addingCharacter = false
        choosingCharacter = false
        characterPickerPresented = false
        characterPickerLocked = false
        adoptCharacter(nextCharacter)
        token = login.token
        sessionId = login.sessionId
        parked = login.parked ?? false
        savedName = name
        // Finished creation stops on the menu, same as a fresh login.
        applyArrivedMenu(menu: login.menu, state: login.state, whenAbsent: .menu)
        clearDisconnectMarker()
        clearShownDisconnect()
        cancelResumeReveal()
        beginReentry()
        replaceTranscript(
            login.lines ?? [],
            animatedScroll: true,
            serverDisconnectedAt: nil,
            trustCursor: false
        )
        endReentry()
        persistAccount()
        if switching {
            resetServerBadge()
        }
        let shownCharacter = login.character.isEmpty ? keptName : login.character
        noteUpdateMessage(login.updateMessage)
        await settleAfterResume(announcement: arrivalAnnouncement(shownCharacter, resumed: login.resumed))
    }

    private func returnToLogin(_ message: String) {
        createGeneration += 1
        clearCreationMemory()
        status = message
    }

    private func clearCreationMemory() {
        setCreateCID(nil)
        creating = false
        createGreeting = nil
        createStep = nil
        resetCreateLog()
        createPassword = nil
        createError = nil
        createBusy = false
        characterMissing = false
        clearCreationSnapshot()
    }

    /// Copies a step's info onto the creation transcript, including a password step.
    /// Lines are stored as the server sent them. An error re-send of the same
    /// info is not copied twice. A new roll, with new info and no error, is always copied.
    /// Each copied block is one section. The rule between sections is drawn by
    /// the view and is not inserted into the text. `infoAnsi`, when the server
    /// sent it, is kept beside the plain lines for that section.
    private func appendCreateLog(_ step: CreateStep) {
        let block = step.info
        let failed = step.error?.isEmpty == false
        if let createLogBlock, block == createLogBlock, failed {
            return
        }
        createLogBlock = block
        let ansiLines = step.infoAnsi.flatMap { $0.isEmpty ? nil : $0 }
        guard block.isEmpty == false || ansiLines != nil else { return }
        createLog.append(CreateLogSection(lines: block, ansiLines: ansiLines))
    }

    private func resetCreateLog() {
        createLog = []
        createLogBlock = nil
    }

    /// Every decoded step, including a reroll whose kind, label, and options match.
    /// A step `error` that is an IM server code is replaced for the red label.
    /// A non-empty `message` on that step is shown instead, unchanged.
    /// `info` is still copied unchanged.
    private func publishCreateStep(_ step: CreateStep, in object: [String: Any]) {
        var step = step
        if let error = step.error, error.isEmpty == false {
            let source = (object["step"] as? [String: Any]) ?? object
            step.error = creationFailureText(in: source) ?? creationErrorCopy(error)
        }
        createStep = step
        createStepSerial += 1
        appendCreateLog(step)
        persistCreationSnapshot()
    }

    /// Keeps the in-memory id and the `createCID` default together.
    private func setCreateCID(_ cid: String?) {
        createCID = cid
        if let cid, cid.isEmpty == false {
            defaults.set(cid, forKey: StoreKey.createCID)
        } else {
            defaults.removeObject(forKey: StoreKey.createCID)
        }
        persistCreationSnapshot()
    }

    /// Writes the open wizard so backgrounding or a relaunch can resume it.
    /// The password the player typed is not stored.
    private func persistCreationSnapshot() {
        guard creating else {
            clearCreationSnapshot()
            return
        }
        var snap: [String: Any] = [
            "name": createName,
            "email": createEmail,
            "log": createLog.map { section -> [String: Any] in
                var row: [String: Any] = ["lines": section.lines]
                if let ansi = section.ansiLines {
                    row["ansiLines"] = ansi
                }
                return row
            }
        ]
        if let cid = createCID, cid.isEmpty == false {
            snap["cid"] = cid
        }
        if let greeting = createGreeting {
            snap["greeting"] = greeting
        }
        if let createError, createError.isEmpty == false {
            snap["createError"] = createError
        }
        if let step = createStep {
            var stepObject: [String: Any] = [
                "kind": step.kind,
                "label": step.label,
                "info": step.info,
                "options": step.options.map { ["value": $0.value, "label": $0.label] }
            ]
            if let ansi = step.infoAnsi {
                stepObject["infoAnsi"] = ansi
            }
            if let error = step.error {
                stepObject["error"] = error
            }
            if let email = step.email {
                stepObject["email"] = email
            }
            snap["step"] = stepObject
        }
        if let block = createLogBlock {
            snap["logBlock"] = block
        }
        guard JSONSerialization.isValidJSONObject(snap),
              let data = try? JSONSerialization.data(withJSONObject: snap) else { return }
        defaults.set(data, forKey: StoreKey.createSnapshot)
    }

    /// Puts back a creation that was still open. True when the wizard or the
    /// name form should stay on screen. The server draft is left in place.
    private func restorePersistedCreation() -> Bool {
        guard let data = defaults.data(forKey: StoreKey.createSnapshot),
              let snap = jsonObject(data) else { return false }
        creating = true
        createName = (snap["name"] as? String) ?? ""
        createEmail = (snap["email"] as? String) ?? ""
        createGreeting = snap["greeting"] as? String
        createError = snap["createError"] as? String
        createBusy = false
        createPassword = nil
        if let cid = stringField(snap, "cid") {
            setCreateCID(cid)
        }
        if let stepObject = snap["step"], let step = CreateStep.decodeJSON(stepObject) {
            createStep = step
            createStepSerial += 1
        }
        if let rows = snap["log"] as? [[String: Any]] {
            createLog = rows.map { row in
                CreateLogSection(
                    lines: (row["lines"] as? [String]) ?? [],
                    ansiLines: row["ansiLines"] as? [String]
                )
            }
        }
        createLogBlock = snap["logBlock"] as? [String]
        persistCreationSnapshot()
        return creating
    }

    private func clearCreationSnapshot() {
        defaults.removeObject(forKey: StoreKey.createSnapshot)
    }

    /// A creation left open when the app died and no snapshot could restore it.
    /// The stored id is cleared and DELETE /v1/create/{cid} is sent without waiting.
    private func discardOrphanedCreation() {
        guard let cid = defaults.string(forKey: StoreKey.createCID), cid.isEmpty == false else { return }
        defaults.removeObject(forKey: StoreKey.createCID)
        deleteCreation(cid)
    }

    /// A response that arrived after Cancel. Abort that creation and do not log in.
    private func abortLateCreation(_ data: Data) {
        guard let object = jsonObject(data), let cid = stringField(object, "cid") else { return }
        deleteCreation(cid)
    }

    /// Busy and MUD-timeout responses stay on the form (and on the current step).
    /// They do not raise the proxy or server dialog.
    private func presentCreationInlineError(_ message: String, phase: CreatePhase) {
        createError = message
        presentCreateFailure(message, phase: phase)
    }

    private func presentCreateFailure(_ message: String, phase: CreatePhase) {
        if phase == .start || createStep == nil {
            createError = message
            persistCreationSnapshot()
            return
        }
        var step = createStep!
        step.error = message
        createStep = step
        persistCreationSnapshot()
    }

    private func decodeCreateStep(in object: [String: Any]) -> CreateStep? {
        if let nested = object["step"], let step = CreateStep.decodeJSON(nested) {
            return step
        }
        return CreateStep.decodeJSON(object)
    }

    private func creationEndedMessage(_ object: [String: Any]) -> String? {
        let raw = (object["status"] as? String) ?? (object["state"] as? String) ?? ""
        let status = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let aborted = status == "aborted" || object["aborted"] as? Bool == true
        let closed = status == "closed" || object["closed"] as? Bool == true
        guard aborted || closed else { return nil }
        if let shown = creationFailureText(in: object) {
            return shown
        }
        return creationErrorCopy(aborted ? "aborted" : "closed")
    }

    /// The `error` field, before it is turned into a sentence. Empty when absent.
    private func rawCreationError(_ data: Data) -> String {
        (jsonObject(data)?["error"] as? String) ?? ""
    }

    private func isAbortError(_ error: String) -> Bool {
        let key = error.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key == "aborted" || key == "closed"
    }

    /// A greeting is one string, or an array of strings joined with newlines.
    /// Each line is kept exactly as the server sent it.
    private func greetingText(_ value: Any?) -> String? {
        if let text = value as? String {
            return text
        }
        if let lines = value as? [String] {
            return lines.joined(separator: "\n")
        }
        if let items = value as? [Any] {
            var lines: [String] = []
            for item in items {
                guard let line = item as? String else { return nil }
                lines.append(line)
            }
            return lines.joined(separator: "\n")
        }
        return nil
    }

    private func errorText(from data: Data, status: Int) -> String {
        if let sentence = deletedCharacterSentence(in: data) {
            return sentence
        }
        if let object = jsonObject(data), let shown = creationFailureText(in: object) {
            return shown
        }
        if (200...299).contains(status) {
            return "Character creation returned an unexpected response."
        }
        return "Creation failed (\(status))"
    }

    /// A non-empty server `message` is returned unchanged. Otherwise `error`
    /// is a known creation code, or the server's own words.
    private func creationFailureText(in object: [String: Any]) -> String? {
        if let message = object["message"] as? String,
           message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return message
        }
        guard let error = object["error"] as? String, error.isEmpty == false else { return nil }
        return creationErrorCopy(error)
    }

    /// IM server creation codes shown on the form and after a creation ends.
    /// `exists` keeps the sentence this app already used. Any other string,
    /// including a MUD sentence, is returned unchanged.
    /// Greetings, step info, and transcript lines are not passed through here.
    private func creationErrorCopy(_ error: String) -> String {
        let code = error.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.compare("short", options: .caseInsensitive) == .orderedSame {
            return "That name is too short."
        }
        if code.compare("long", options: .caseInsensitive) == .orderedSame {
            return "That name is too long."
        }
        if code.compare("nonalpha", options: .caseInsensitive) == .orderedSame {
            return "Names can only use letters."
        }
        if code.compare("registered", options: .caseInsensitive) == .orderedSame {
            return "That name is being registered. Try another."
        }
        if code.compare("banned", options: .caseInsensitive) == .orderedSame
            || code.compare("locked", options: .caseInsensitive) == .orderedSame {
            return "That name can't be used right now."
        }
        if code.compare("name", options: .caseInsensitive) == .orderedSame {
            return "That name was not accepted."
        }
        if code.compare("email", options: .caseInsensitive) == .orderedSame {
            return "That email address is invalid."
        }
        if code.compare("exists", options: .caseInsensitive) == .orderedSame {
            return "That name has already been taken"
        }
        if code.compare("aborted", options: .caseInsensitive) == .orderedSame {
            return "Creation was cancelled."
        }
        if code.compare("closed", options: .caseInsensitive) == .orderedSame {
            return "The game closed the connection."
        }
        return error
    }

    private func stringField(_ object: [String: Any], _ key: String) -> String? {
        guard let value = object[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func jsonObject(_ data: Data) -> [String: Any]? {
        guard data.isEmpty == false else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func createSend(
        method: String,
        path: String,
        json: [String: Any]?
    ) async throws -> (status: Int, data: Data) {
        var req = URLRequest(url: url(path))
        req.httpMethod = method
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw HTTPFailure(status: 0, message: "No response from the IM server.")
        }
        return (http.statusCode, data)
    }

    /// Does not wait. A proxy or MUD outage still raises the shared alert.
    /// 404 and 410 mean the creation is already gone, so those stay quiet.
    private func deleteCreation(_ cid: String) {
        Task { await performDeleteCreation(cid) }
    }

    private func performDeleteCreation(_ cid: String) async {
        do {
            let http = try await createSend(
                method: "DELETE",
                path: "/v1/create/\(pathComponent(cid))",
                json: nil
            )
            if http.status == 404 || http.status == 410 {
                return
            }
            if let kind = OutageKind.http(status: http.status, data: http.data) {
                reportOutage(kind, retry: .delete(cid))
            }
        } catch {
            if let kind = OutageKind.transport(error) {
                reportOutage(kind, retry: .delete(cid))
            }
        }
    }

    private func pathComponent(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    /// Opens the name-bar list and refreshes it from the server when a bearer is available.
    func openCharacterPicker() {
        if characterDeleteActive && menuBusy { return }
        characterPickerLocked = choosingCharacter && token == nil
        characterPickerPresented = true
        Task { await refreshDeviceCharacters() }
    }

    /// Puts `name` on screen, catches its transcript up with `GET /since`, and claims pushes.
    func switchToCharacter(_ name: String) async {
        if characterDeleteActive && menuBusy { return }
        let key = characterKey(name)
        if token != nil, let character, namesEqual(character, name) {
            characterPickerPresented = false
            characterPickerLocked = false
            choosingCharacter = false
            await claimActive()
            notePrefsSession()
            return
        }
        if token != nil {
            snapshotActive()
            stopLive()
        }
        guard let slot = held[key] else { return }
        choosingCharacter = false
        characterPickerLocked = false
        characterPickerPresented = false
        addingCharacter = false
        install(slot)
        let screen = screenGeneration
        beginReentry()
        let outcome = await fetchSince(adoptDeath: false)
        // A newer switch, unlink, or quit owns the screen. Do not retire them
        // or unpark the character this call already left.
        guard screen == screenGeneration else {
            cancelReentry()
            return
        }
        switch outcome {
        case .superseded:
            // Another switch or a background stop owns the screen now.
            cancelReentry()
            return
        case .ready, .detached, .closed:
            endReentry()
        default:
            cancelReentry()
        }
        switch outcome {
        case .superseded:
            // The first switch already returned. A late body must not retire
            // whoever is on screen or write their status.
            return
        case .closed:
            await retireActiveCharacter(statusMessage: "MUD session closed (idle, unlink, or logout).")
            return
        case .rejected:
            forgetActiveToken()
            await showRemainingOrLogin(statusMessage: "That character's session ended.")
            return
        case .detached:
            // Their scrollback stays up, with Reconnect. Do not enter the game.
            stopLive()
            return
        case .outage(let kind):
            reportOutage(kind)
        case .ready, .offline:
            break
        }
        if isDetached {
            stopLive()
            return
        }
        guard token != nil, screen == screenGeneration else { return }
        persistAccount()
        await claimActive()
        guard screen == screenGeneration else { return }
        let foreground = inForeground
        await setParked(foreground ? false : true)
        guard token != nil, screen == screenGeneration else { return }
        if foreground, desiredParked == false {
            startLive()
        }
        if atMenu, let character {
            status = "At the menu as \(character)."
        } else if let character {
            status = "Playing as \(character)"
        }
        await PushRegistration.flush(session: self)
        guard screen == screenGeneration else { return }
        notePrefsSession()
    }

    /// Login cover. The character on screen stays connected, including their password.
    func beginAddingCharacter() {
        snapshotActive()
        addingCharacter = true
        characterPickerPresented = false
        assignNameFromApp("")
        password = ""
        characterMissing = false
        status = "Log in another character."
    }

    /// Leaves the login cover and restores the on-screen character's name and password.
    func cancelAddingCharacter() {
        addingCharacter = false
        characterMissing = false
        if let character, character.isEmpty == false {
            assignNameFromApp(character)
            password = resolvedPassword(for: character)
        }
        if choosingCharacter {
            characterPickerLocked = true
            characterPickerPresented = true
        }
    }

    private func loadRoster() {
        let stored = defaults.stringArray(forKey: RosterKey.names) ?? []
        var names: [String] = []
        for entry in stored {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { continue }
            guard names.contains(where: { namesEqual($0, trimmed) }) == false else { continue }
            guard let savedToken = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.token, trimmed)),
                  let savedSession = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.sessionId, trimmed)) else {
                continue
            }
            names.append(trimmed)
            let seq = Int64(defaults.string(forKey: scopedKey(StoreKey.lastSeq, character: trimmed)) ?? "") ?? 0
            let savedPassword = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.password, trimmed)) ?? ""
            held[characterKey(trimmed)] = HeldCharacter(
                name: trimmed,
                password: savedPassword,
                token: savedToken,
                sessionId: savedSession,
                lines: [],
                lastSeq: seq,
                vitals: savedVitals(for: trimmed),
                headerSeq: 0,
                atMenu: false,
                parked: true,
                roomExits: nil,
                exitScan: RoomExitScan(),
                command: "",
                didApplyEntryBacklog: false,
                menuExit: false,
                liveDeathEpoch: 0,
                menuDeathEpoch: 0
            )
        }
        rosterNames = names
        loadDisplayNames()
    }

    private func resolvedActiveName(fallback: String) -> String {
        let saved = defaults.string(forKey: RosterKey.active) ?? ""
        if saved.isEmpty == false, let match = rosterNames.first(where: { namesEqual($0, saved) }) {
            return match
        }
        if fallback.isEmpty == false, let match = rosterNames.first(where: { namesEqual($0, fallback) }) {
            return match
        }
        return rosterNames.first ?? ""
    }

    private func rememberCharacter(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return }
        if let index = rosterNames.firstIndex(where: { namesEqual($0, trimmed) }) {
            rosterNames[index] = trimmed
        } else {
            rosterNames.append(trimmed)
        }
        rosterNames.sort { lhs, rhs in
            let lhsActive = character.map { namesEqual($0, lhs) } ?? false
            let rhsActive = character.map { namesEqual($0, rhs) } ?? false
            if lhsActive != rhsActive { return lhsActive }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        defaults.set(rosterNames, forKey: RosterKey.names)
        if let character, character.isEmpty == false {
            defaults.set(character, forKey: RosterKey.active)
        }
        persistDisplayNames()
    }

    /// Copies the on-screen character into the roster without closing their MUD session.
    private func snapshotActive() {
        guard let token, token.isEmpty == false,
              let sessionId, sessionId.isEmpty == false,
              let character, character.isEmpty == false else { return }
        persistCursor()
        let savedPassword = resolvedPassword(for: character)
        if savedPassword.isEmpty == false {
            SessionSecrets.set(savedPassword, account: SessionSecrets.slot(SessionSecrets.Account.password, character))
        }
        SessionSecrets.set(token, account: SessionSecrets.slot(SessionSecrets.Account.token, character))
        SessionSecrets.set(sessionId, account: SessionSecrets.slot(SessionSecrets.Account.sessionId, character))
        held[characterKey(character)] = HeldCharacter(
            name: character,
            password: savedPassword,
            token: token,
            sessionId: sessionId,
            lines: lines,
            lastSeq: lastSeq,
            vitals: vitals,
            headerSeq: headerSeq,
            atMenu: atMenu,
            parked: parked,
            roomExits: roomExits,
            exitScan: exitScan,
            command: command,
            didApplyEntryBacklog: didApplyEntryBacklog,
            menuExit: menuExit,
            liveDeathEpoch: liveDeathEpoch,
            menuDeathEpoch: menuDeathEpoch,
            detached: isDetached,
            detachReason: detachReason,
            colourCarry: colourCarry,
            lineColourStarts: colourStarts
        )
        rememberCharacter(character)
    }

    private func resolvedPassword(for owner: String) -> String {
        let stored = held[characterKey(owner)]?.password ?? ""
        let keychain = SessionSecrets.get(SessionSecrets.slot(SessionSecrets.Account.password, owner)) ?? ""
        if addingCharacter {
            if stored.isEmpty == false { return stored }
            return keychain
        }
        if let character, namesEqual(character, owner), password.isEmpty == false {
            return password
        }
        if stored.isEmpty == false { return stored }
        return keychain
    }

    private func install(_ slot: HeldCharacter) {
        screenGeneration += 1
        canonicalCarry = ""
        canonicalCarryOwner = characterKey(slot.name)
        CharacterPreferenceScope.adopt(slot.name)
        assignNameFromApp(slot.name)
        savedName = slot.name
        password = slot.password.isEmpty ? resolvedPassword(for: slot.name) : slot.password
        token = slot.token
        sessionId = slot.sessionId
        character = slot.name
        colourCarry = slot.colourCarry
        colourStarts = slot.lineColourStarts
        lines = slot.lines
        lastSeq = slot.lastSeq
        // Nil vitals means this character has no prompt yet. Do not keep the
        // seq gate from a previous visit, or their next prompt is ignored.
        if let stored = slot.vitals {
            vitals = stored
            headerSeq = slot.headerSeq
        } else {
            vitals = savedVitals(for: slot.name)
            headerSeq = 0
        }
        atMenu = slot.atMenu
        isDetached = slot.detached
        detachReason = slot.detachReason
        if isDetached, detachReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            detachReason = "Disconnected from the game."
        }
        if characterDeleteSettled == false && characterDeleted == false {
            characterDeleteActive = false
            characterDeleteSent = false
        }
        parked = slot.parked
        roomExits = slot.roomExits
        exitScan = slot.exitScan
        command = slot.command
        didApplyEntryBacklog = slot.didApplyEntryBacklog
        menuExit = false
        menuBusy = false
        liveDeathEpoch = slot.liveDeathEpoch
        menuDeathEpoch = slot.menuDeathEpoch
        pendingVitals = nil
        liveDeathInBatch = false
        liveProgress = []
        progressPulse = nil
        hilitedWord = nil
        cancelResumeReveal()
        savedTokenAvailable = true
        defaults.set(slot.name, forKey: StoreKey.character)
        defaults.set(slot.name, forKey: StoreKey.name)
        defaults.set(slot.name, forKey: RosterKey.active)
        rememberCharacter(slot.name)
        notePrefsSession()
    }

    /// Drops the on-screen bearer. The password stays so the name can be entered again.
    private func forgetActiveToken() {
        screenGeneration += 1
        clearDetached()
        let retiring = character
        stopLive()
        cancelResumeReveal()
        if let retiring, retiring.isEmpty == false {
            SessionSecrets.set(nil, account: SessionSecrets.slot(SessionSecrets.Account.token, retiring))
            SessionSecrets.set(nil, account: SessionSecrets.slot(SessionSecrets.Account.sessionId, retiring))
            held.removeValue(forKey: characterKey(retiring))
            rosterNames.removeAll { namesEqual($0, retiring) }
            defaults.set(rosterNames, forKey: RosterKey.names)
        }
        clearSessionSecrets()
        token = nil
        sessionId = nil
        savedTokenAvailable = false
        notePrefsSession()
    }

    /// The on-screen character's MUD session is already closed. Someone else may still be logged in.
    /// Their tokens stay. Nobody is installed in their place.
    /// `toLoginScreen` is Quit: the name and password screen, even when others remain.
    private func retireActiveCharacter(statusMessage: String, toLoginScreen: Bool = false) async {
        screenGeneration += 1
        let screen = screenGeneration
        clearDetached()
        characterDeleteActive = false
        characterDeleteSent = false
        let retiring = character
        let retiringPassword = resolvedPassword(for: retiring ?? name)
        reportedDeviceCount = nil
        stopLive()
        cancelResumeReveal()
        resumeSeparatorID = nil
        if let retiring, retiring.isEmpty == false {
            if retiringPassword.isEmpty == false {
                SessionSecrets.set(retiringPassword, account: SessionSecrets.slot(SessionSecrets.Account.password, retiring))
            }
            SessionSecrets.set(nil, account: SessionSecrets.slot(SessionSecrets.Account.token, retiring))
            SessionSecrets.set(nil, account: SessionSecrets.slot(SessionSecrets.Account.sessionId, retiring))
            held.removeValue(forKey: characterKey(retiring))
            rosterNames.removeAll { namesEqual($0, retiring) }
            defaults.set(rosterNames, forKey: RosterKey.names)
        }
        SessionSecrets.set(nil, account: SessionSecrets.Account.token)
        SessionSecrets.set(nil, account: SessionSecrets.Account.sessionId)
        lines = []
        resetColourCarry()
        forgetRoomExits()
        lastSeq = 0
        atMenu = false
        menuBusy = false
        menuExit = false
        command = ""
        parked = false
        pendingVitals = nil
        vitals = nil
        headerSeq = 0
        hilitedWord = nil
        let remaining = rosterNames
        token = nil
        sessionId = nil
        if toLoginScreen || remaining.isEmpty {
            character = nil
            choosingCharacter = false
            characterPickerPresented = false
            characterPickerLocked = false
            addingCharacter = false
            defaults.removeObject(forKey: StoreKey.character)
            defaults.removeObject(forKey: RosterKey.active)
            if remaining.isEmpty {
                zeroLocalBadge()
            }
            savedTokenAvailable = false
            notePrefsSession()
            status = statusMessage
            return
        }
        // Picker with nobody selected. Do not install the one character left.
        choosingCharacter = true
        character = nil
        savedTokenAvailable = true
        notePrefsSession()
        characterPickerLocked = true
        characterPickerPresented = true
        status = "Choose a character."
        guard screen == screenGeneration else { return }
        await refreshDeviceCharacters()
    }

    private func showRemainingOrLogin(statusMessage: String) async {
        let screen = screenGeneration
        let remaining = rosterNames
        if remaining.isEmpty {
            character = nil
            choosingCharacter = false
            characterPickerPresented = false
            characterPickerLocked = false
            token = nil
            sessionId = nil
            notePrefsSession()
            defaults.removeObject(forKey: StoreKey.character)
            defaults.removeObject(forKey: RosterKey.active)
            status = statusMessage
            return
        }
        // Nobody is selected, including when only one character is still saved.
        choosingCharacter = true
        character = nil
        token = nil
        sessionId = nil
        notePrefsSession()
        characterPickerLocked = true
        characterPickerPresented = true
        status = "Choose a character."
        guard screen == screenGeneration else { return }
        await refreshDeviceCharacters()
    }

    /// `POST /active`. A 409 before the device token exists is ignored; `/device` claims again.
    private func claimActive() async {
        guard token != nil, sessionId != nil else { return }
        do {
            _ = try await post("/active", [:])
        } catch let failure as HTTPFailure {
            if failure.status == 409 || failure.status == 400 {
                return
            }
        } catch {
            return
        }
    }

    private func refreshDeviceCharacters() async {
        let bearer: String
        let id: String
        if let token, let sessionId {
            bearer = token
            id = sessionId
        } else if let slot = held.values.first(where: { $0.token.isEmpty == false && $0.sessionId.isEmpty == false }) {
            bearer = slot.token
            id = slot.sessionId
        } else {
            return
        }
        guard let requestURL = sessionURL("/characters", sessionId: id) else { return }
        var req = URLRequest(url: requestURL)
        req.httpMethod = "GET"
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let list = try? JSONDecoder().decode(DeviceCharacterList.self, from: data) else { return }
            reportedDeviceCount = list.count
            if list.limit > 0 {
                reportedDeviceLimit = list.limit
            }
        } catch {
            return
        }
    }

    private func noteDeviceCounts(bound: Bool?, count: Int?, limit: Int?) {
        if let limit, limit > 0 {
            reportedDeviceLimit = limit
        }
        if bound == true, let count {
            reportedDeviceCount = count
        }
    }

    private static func isDeviceLimit(_ data: Data) -> Bool {
        guard data.isEmpty == false,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = object["error"] as? String else { return false }
        return isDeviceLimit(message: error)
    }

    private static func isDeviceLimit(message: String) -> Bool {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare("device limit", options: .caseInsensitive) == .orderedSame
    }

    /// Login copy that means the name is not a character yet. The create
    /// button is always on the login screen; this is the extra offer beside the error.
    private static func indicatesMissingCharacter(_ message: String) -> Bool {
        let text = message.lowercased()
        let phrases = [
            "does not exist",
            "doesn't exist",
            "doesnt exist",
            "no such",
            "unknown character",
            "unknown player",
            "unknown name",
            "no character",
            "no player",
            "character not found",
            "player not found",
            "name not found",
            "not exist",
            "did i get that right"
        ]
        return phrases.contains { text.contains($0) }
    }
}
