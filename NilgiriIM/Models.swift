import Foundation

struct LoginResponse: Decodable {
    let token: String
    let sessionId: String
    let character: String
    let lines: [LineDTO]?
    /// True when this login reattached a session that was already open.
    let resumed: Bool?
    /// False after a successful reattach; the server clears park on resume.
    let parked: Bool?
    /// Epoch milliseconds when the server dropped the session. Older servers omit it.
    let disconnectedAt: Int64?
    /// True while the character is sitting on the welcome menu.
    /// Fresh logins and finished creations are at the menu. A linkdead
    /// reattach that is already in the game sends false.
    let menu: Bool?
    /// `menu` or `playing`. The boolean `menu` wins when both are present.
    let state: String?
    /// Whether this session may receive pushes. Omitted by older servers.
    let active: Bool?
    /// False when this call did not store a device token. The session still stands.
    let deviceBound: Bool?
    /// Characters already on this device when `deviceBound` is true, else 0.
    let deviceCount: Int?
    /// Server cap. The app also refuses a seventh character locally.
    let deviceLimit: Int?
    /// Sentence when this build differs from the published version. Older servers omit it.
    let updateMessage: String?

    private enum CodingKeys: String, CodingKey {
        case token, sessionId, character, lines, resumed, parked, disconnectedAt, menu, state
        case active, deviceBound, deviceCount, deviceLimit, updateMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decode(String.self, forKey: .token)
        sessionId = try container.decode(String.self, forKey: .sessionId)
        character = try container.decode(String.self, forKey: .character)
        lines = try container.decodeIfPresent([LineDTO].self, forKey: .lines)
        resumed = try container.decodeIfPresent(Bool.self, forKey: .resumed)
        parked = try container.decodeIfPresent(Bool.self, forKey: .parked)
        disconnectedAt = EpochMillis.decodeIfPresent(container, forKey: .disconnectedAt)
        menu = JSONBool.decodeIfPresent(container, forKey: .menu)
        state = JSONBool.stringIfPresent(container, forKey: .state)
        active = JSONBool.decodeIfPresent(container, forKey: .active)
        deviceBound = JSONBool.decodeIfPresent(container, forKey: .deviceBound)
        deviceCount = Self.decodeCount(container, forKey: .deviceCount)
        deviceLimit = Self.decodeCount(container, forKey: .deviceLimit)
        updateMessage = try container.decodeIfPresent(String.self, forKey: .updateMessage)
    }

    private static func decodeCount(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Int? {
        guard container.contains(key) else { return nil }
        if (try? container.decodeNil(forKey: key)) == true { return nil }
        if let value = try? container.decode(Int.self, forKey: key) { return value }
        if let value = try? container.decode(Double.self, forKey: key), value.isFinite {
            return Int(value)
        }
        return nil
    }
}

/// `GET /v1/sessions/{id}/characters`. Bearers stay on this phone; the list
/// only names who is already logged in on the device.
struct DeviceCharacterList: Decodable {
    let limit: Int
    let count: Int
    let deviceBound: Bool
    let characters: [DeviceCharacter]

    private enum CodingKeys: String, CodingKey {
        case limit, count, deviceBound, characters
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limit = (try? container.decode(Int.self, forKey: .limit)) ?? 6
        count = (try? container.decode(Int.self, forKey: .count)) ?? 0
        deviceBound = JSONBool.decodeIfPresent(container, forKey: .deviceBound) ?? false
        characters = (try? container.decode([DeviceCharacter].self, forKey: .characters)) ?? []
    }
}

struct DeviceCharacter: Decodable {
    let sessionId: String
    let character: String
    let active: Bool

    private enum CodingKeys: String, CodingKey {
        case sessionId, character, active
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = (try? container.decode(String.self, forKey: .sessionId)) ?? ""
        character = (try? container.decode(String.self, forKey: .character)) ?? ""
        active = JSONBool.decodeIfPresent(container, forKey: .active) ?? false
    }
}

struct LineDTO: Decodable, Identifiable, Equatable {
    /// Server lines use their seq. Local separators use `localID` so they do not
    /// collide with a server seq or move the since cursor.
    var id: String { localID ?? String(seq) }
    let seq: Int64
    let at: Int64
    let kind: String
    let text: String
    var localID: String?
    /// Set only for a local disconnect separator. Server lines leave this nil.
    var disconnectAt: Date?

    var isServerLine: Bool { localID == nil }
    var isSeparator: Bool { kind == "separator" }

    init(seq: Int64, at: Int64, kind: String, text: String, localID: String? = nil, disconnectAt: Date? = nil) {
        self.seq = seq
        self.at = at
        self.kind = kind
        self.text = text
        self.localID = localID
        self.disconnectAt = disconnectAt
    }

    private enum CodingKeys: String, CodingKey {
        case seq, at, kind, text
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        seq = try container.decode(Int64.self, forKey: .seq)
        at = try container.decode(Int64.self, forKey: .at)
        kind = try container.decode(String.self, forKey: .kind)
        text = try container.decode(String.self, forKey: .text)
        localID = nil
        disconnectAt = nil
    }
}

enum DisconnectSeparator {
    /// Absolute instant from server epoch milliseconds. `Date` has no zone;
    /// `stamp(at:)` is what places it on the device clock.
    static func date(epochMilliseconds ms: Int64) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }

    /// `Oct 23, 2026 17:14:32` — en_US_POSIX, 24-hour, no dashes.
    /// Always the device zone (`TimeZone.current`) and that zone's gregorian calendar.
    /// No zone identifier is hardcoded, and the server's zone is never consulted.
    /// The zone is applied after the POSIX locale: that locale otherwise formats in GMT.
    static func stamp(at date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "MMM d, yyyy HH:mm:ss"
        return formatter.string(from: date)
    }
}

struct SinceResponse: Decodable {
    let closed: Bool
    let lines: [LineDTO]
    /// Epoch milliseconds when the server dropped the session. Later polls omit it.
    let disconnectedAt: Int64?
    /// True when a restarted server restored the session but it is not attached yet.
    /// Later polls omit it. A real close leaves it out.
    let resumed: Bool?
    /// Present on every since. True while the welcome menu is up.
    let menu: Bool?
    /// `menu` or `playing` when the server sends it beside `menu`.
    let state: String?

    private enum CodingKeys: String, CodingKey {
        case closed, lines, disconnectedAt, resumed, menu, state
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        closed = try container.decode(Bool.self, forKey: .closed)
        lines = try container.decode([LineDTO].self, forKey: .lines)
        disconnectedAt = EpochMillis.decodeIfPresent(container, forKey: .disconnectedAt)
        resumed = try container.decodeIfPresent(Bool.self, forKey: .resumed)
        menu = JSONBool.decodeIfPresent(container, forKey: .menu)
        state = JSONBool.stringIfPresent(container, forKey: .state)
    }
}

/// `menu` is a JSON boolean. A 0/1 or "true"/"false" is accepted so one odd
/// value does not fail the whole login or since body.
enum JSONBool {
    static func decodeIfPresent<K: CodingKey>(
        _ container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> Bool? {
        guard container.contains(key) else { return nil }
        if (try? container.decodeNil(forKey: key)) == true { return nil }
        if let value = try? container.decode(Bool.self, forKey: key) { return value }
        if let value = try? container.decode(Int.self, forKey: key) {
            if value == 1 { return true }
            if value == 0 { return false }
        }
        if let raw = try? container.decode(String.self, forKey: key) {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func stringIfPresent<K: CodingKey>(
        _ container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> String? {
        guard container.contains(key) else { return nil }
        if (try? container.decodeNil(forKey: key)) == true { return nil }
        return try? container.decode(String.self, forKey: key)
    }
}

/// `disconnectedAt` is epoch milliseconds. Servers send an integer, sometimes a
/// JSON number that decodes as a double, and older servers leave the field out.
enum EpochMillis {
    static func decodeIfPresent<K: CodingKey>(
        _ container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> Int64? {
        guard container.contains(key) else { return nil }
        if (try? container.decodeNil(forKey: key)) == true { return nil }
        if let ms = try? container.decode(Int64.self, forKey: key) {
            return ms > 0 ? ms : nil
        }
        if let ms = try? container.decode(Double.self, forKey: key), ms.isFinite {
            let rounded = ms.rounded()
            // Reject values Double cannot round into Int64. A too-large conversion traps.
            guard rounded > 0, rounded < Double(Int64.max) else { return nil }
            return Int64(rounded)
        }
        return nil
    }
}

struct ErrorResponse: Decodable {
    let error: String
}

/// Why the IM host could not serve this attempt.
/// `proxy` is the machine in front (unreachable, or Apache 502/503).
/// `server` is the MUD itself (`503` and `{"error":"mud_unavailable"}`).
/// Character creation `busy`, `mud_timeout`, `504`, and a `502` whose error
/// mentions timeout are not this dialog. Those stay on the creation form.
enum OutageKind: Equatable {
    case proxy
    case server

    private struct Body: Decodable {
        let error: String?
        let message: String?
    }

    var message: String {
        switch self {
        case .proxy:
            return "Nilgiri proxy is currently unavailable."
        case .server:
            return "Nilgiri server is currently unavailable."
        }
    }

    /// `503` with `mud_unavailable` is the MUD. Any other `502` or `503` is Apache
    /// with the IM server down. A `502` that already carries `mud_unavailable`
    /// is not relabeled as the proxy.
    /// `503` `busy`, `504`, `mud_timeout`, and a `502` whose error contains
    /// "timeout" are creation-form errors, not this alert.
    static func http(status: Int, data: Data) -> OutageKind? {
        let error = body(from: data)?.error
        if error == "mud_unavailable" {
            return status == 503 ? .server : nil
        }
        if isCreationFormFailure(status: status, error: error) {
            return nil
        }
        if status == 502 || status == 503 {
            return .proxy
        }
        return nil
    }

    /// Copy for the creation form. Nil when this response is a real outage.
    /// `busy` is app copy. A timeout uses the server's `message` when it sent one.
    static func creationFormMessage(status: Int, data: Data) -> String? {
        let parsed = body(from: data)
        let error = parsed?.error ?? ""
        guard isCreationFormFailure(status: status, error: parsed?.error) else { return nil }
        if status == 503 && error == "busy" {
            return "Character creation is busy. Try again in a moment."
        }
        let serverMessage = parsed?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if serverMessage.isEmpty == false {
            return serverMessage
        }
        if status == 502 && error.localizedCaseInsensitiveContains("timeout") && error != "mud_timeout" {
            return error
        }
        return "Nilgiri did not answer in time."
    }

    /// `503` `{"error":"busy"}`, `504`, `mud_timeout`, or `502` with "timeout" in the error.
    private static func isCreationFormFailure(status: Int, error: String?) -> Bool {
        let error = error ?? ""
        if status == 503 && error == "busy" { return true }
        if status == 504 || error == "mud_timeout" { return true }
        if status == 502 && error.localizedCaseInsensitiveContains("timeout") { return true }
        return false
    }

    private static func body(from data: Data) -> Body? {
        guard data.isEmpty == false else { return nil }
        return try? JSONDecoder().decode(Body.self, from: data)
    }

    /// DNS, connection refused, timeout, and TLS failures. Other URL errors,
    /// including no network and cancellation, are not this dialog.
    static func transport(_ error: Error) -> OutageKind? {
        guard let code = (error as? URLError)?.code else { return nil }
        switch code {
        case .cannotFindHost,
             .dnsLookupFailed,
             .cannotConnectToHost,
             .timedOut,
             .secureConnectionFailed,
             .serverCertificateUntrusted,
             .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return .proxy
        default:
            return nil
        }
    }
}

/// The MUD status prompt, for example `<30h 100m 97v>` or `<30h 100m 97v fighting>`.
/// Hit points go negative while dying: `<-9h 102m 113v MORTALLY WOUNDED>`.
/// Real sessions put that token on its own line or fused with the text around it,
/// including after a carriage-return redraw. ANSI around the token is ignored.
/// A prompt cut in half across two server lines is not reassembled here.
enum HMVPrompt {
    struct Vitals: Equatable {
        var hp: Int
        var mana: Int
        var moves: Int
        /// Words inside the prompt after the counts (`fighting`, `STUNNED`,
        /// `MORTALLY WOUNDED`). Nil when the prompt is only the three counts.
        var condition: String? = nil

        var label: String { "\(hp)h \(mana)m \(moves)v" }

        /// `hp,mana,moves`, plus the condition when the prompt had one.
        /// Counts may be negative. Older saves are the three counts alone.
        var stored: String {
            guard let condition, condition.isEmpty == false else {
                return "\(hp),\(mana),\(moves)"
            }
            return "\(hp),\(mana),\(moves),\(condition)"
        }

        /// Stunned, incapacitated, mortally wounded, dead, and the same kind of flag.
        /// The prompt's own spelling is kept. Fighting and resting are not these.
        var alarm: String? {
            guard let condition else { return nil }
            let folded = condition.lowercased()
            let markers = [
                "dead", "stun", "incap", "mortal", "dying",
                "unconscious", "paralys", "paralyz", "bleed"
            ]
            guard markers.contains(where: { folded.contains($0) }) else { return nil }
            return condition
        }

        /// The prompt itself says the character is dead. "Mortally wounded" is not.
        var isDead: Bool {
            guard let condition else { return false }
            return condition.range(
                of: #"\bdead\b"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
        }

        /// `INCAPACITATED` or `STUNNED`, including a label forced from a sentence.
        /// Other alarms, fighting, and resting are not held across a bare prompt.
        var heldDownedLabel: String? {
            guard let condition else { return nil }
            let folded = condition.lowercased()
            if folded.contains("incap") { return "INCAPACITATED" }
            if folded.contains("stun") { return "STUNNED" }
            return nil
        }

        static func parse(_ raw: String) -> Vitals? {
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count >= 3,
                  let hp = Int(parts[0]),
                  let mana = Int(parts[1]),
                  let moves = Int(parts[2]) else { return nil }
            let tail = parts.dropFirst(3).joined(separator: ",")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let condition = tail.isEmpty ? nil : tail
            return Vitals(hp: hp, mana: mana, moves: moves, condition: condition)
        }
    }

    /// Removes every prompt from `raw`, including a negative count
    /// (`<-5h 100m 94v MORTALLY WOUNDED>`). The last one supplies the vitals.
    /// Spaces and tabs that follow the prompt are removed with it. ANSI next to
    /// the `>` is left in place, so a reset still applies to the text after it.
    /// Everything else, including a newline or the leading spaces of the next
    /// line, stays byte for byte. An empty result means the line was only a prompt.
    static func strip(_ raw: String) -> (text: String, vitals: Vitals?) {
        let (plain, map) = strippingANSI(raw)
        let ns = plain as NSString
        let matches = promptExpression.matches(in: plain, range: NSRange(location: 0, length: ns.length))
        guard matches.isEmpty == false else { return (raw, nil) }
        var vitals: Vitals?
        var removals: [Range<String.Index>] = []
        for match in matches {
            guard match.numberOfRanges >= 5,
                  let hpRange = Range(match.range(at: 1), in: plain),
                  let manaRange = Range(match.range(at: 2), in: plain),
                  let movesRange = Range(match.range(at: 3), in: plain),
                  let conditionSpan = Range(match.range(at: 4), in: plain),
                  let whole = Range(match.range, in: plain),
                  let hp = Int(plain[hpRange]),
                  let mana = Int(plain[manaRange]),
                  let moves = Int(plain[movesRange]),
                  let original = originalRange(of: whole, in: plain, map: map, raw: raw) else { continue }
            vitals = Vitals(
                hp: hp,
                mana: mana,
                moves: moves,
                condition: conditionText(plain[conditionSpan])
            )
            removals.append(original)
            removals.append(contentsOf: trailingSeparators(after: original.upperBound, in: raw))
        }
        guard removals.isEmpty == false else { return (raw, vitals) }
        let holes = merged(removals)
        var text = ""
        var cursor = raw.startIndex
        for hole in holes {
            if cursor < hole.lowerBound {
                text.append(contentsOf: raw[cursor..<hole.lowerBound])
            }
            cursor = max(cursor, hole.upperBound)
        }
        if cursor < raw.endIndex {
            text.append(contentsOf: raw[cursor...])
        }
        if text.isEmpty { return ("", vitals) }
        let (remainder, _) = strippingANSI(text)
        let visible = remainder.contains { $0.isNewline == false && $0 != " " && $0 != "\t" }
        if visible { return (text, vitals) }
        // Prompt plus its separator, or only a color code. A newline is a blank line.
        if remainder.contains(where: \.isNewline) { return (text, vitals) }
        return ("", vitals)
    }

    /// `Sorry, you are dead.` and `You are DEAD!!`. A longer line that only
    /// mentions those words is not the game's death sentence.
    static func announcesDeath(_ raw: String) -> Bool {
        let (plain, _) = strippingANSI(raw)
        var folded = plain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while folded.last == "." || folded.last == "!" {
            folded.removeLast()
        }
        folded = folded.trimmingCharacters(in: .whitespacesAndNewlines)
        return folded == "sorry, you are dead" || folded == "you are dead"
    }

    /// Overlay text for a Nilgiri award, in the order the sentences appear.
    /// The stored line is not read for editing: callers keep the MUD text.
    ///
    /// Experience is its own line: `You gain 87 experience points!`
    /// (also `point`, or a trailing `.`). `You gain 18 practice sessions.`
    /// and `You gain 11 hit points.` are not experience.
    ///
    /// A level-up starts `You raise a level!` and then lists practice
    /// sessions, hit points, mana, movement, and sometimes a skill percent.
    /// That opening sentence is the announcement. A say or gossip that only
    /// mentions the words does not start with it.
    static func progressBanners(in raw: String) -> [String] {
        let (plain, _) = strippingANSI(raw)
        var banners: [String] = []
        for piece in plain.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let visible = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard visible.isEmpty == false else { continue }
            if visible.range(
                of: #"^you raise a level!"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil {
                banners.append("LEVEL!")
                continue
            }
            if let amount = experienceAward(in: visible) {
                banners.append("+\(amount) XP!")
            }
        }
        return banners
    }

    /// `You gain 87 experience points!` as the whole visible line.
    private static func experienceAward(in visible: String) -> Int? {
        let range = NSRange(visible.startIndex..., in: visible)
        guard let match = experienceExpression.firstMatch(in: visible, options: [], range: range),
              match.numberOfRanges >= 2,
              let amountRange = Range(match.range(at: 1), in: visible) else { return nil }
        return Int(visible[amountRange])
    }

    private static let experienceExpression: NSRegularExpression = {
        let pattern = #"^you gain (\d+) experience points?[!.]*$"#
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    /// Status-bar label for a downed sentence the prompt did not carry.
    /// The last matching line wins. A prompt fused onto the text is ignored,
    /// and the sentence itself is left in the transcript.
    ///
    /// Incapacitated: `You are incapacitated and will slowly die if not aided.`
    /// Stunned: `You are stunned, but will probably regain consciousness again.`
    /// The comma is optional. Trailing `.` and `!` are optional. Extra words
    /// on that same line are not the sentence.
    static func announcedAlarm(_ raw: String) -> String? {
        let (plain, _) = strippingANSI(strip(raw).text)
        var label: String?
        for line in plain.split(whereSeparator: \.isNewline) {
            if let found = downedSentence(line) {
                label = found
            }
        }
        return label
    }

    /// The condition words, or nil when the prompt had none.
    private static func conditionText(_ raw: Substring) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text)
    }

    /// One visible line, commas removed, case folded, trailing `.`/`!` dropped.
    private static func downedSentence(_ raw: Substring) -> String? {
        var folded = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while let last = folded.last, last == "." || last == "!" {
            folded.removeLast()
        }
        folded = folded.trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = folded
            .replacingOccurrences(of: ",", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        switch collapsed {
        case "you are incapacitated and will slowly die if not aided":
            return "INCAPACITATED"
        case "you are stunned but will probably regain consciousness again":
            return "STUNNED"
        default:
            return nil
        }
    }

    /// Spaces and tabs after the prompt. Color codes between `>` and those
    /// spaces are skipped, not deleted, and a newline stops the scan so the
    /// next line's own indent is left alone.
    private static func trailingSeparators(
        after start: String.Index,
        in raw: String
    ) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = start
        while index < raw.endIndex {
            if raw[index] == " " || raw[index] == "\t" {
                let begin = index
                while index < raw.endIndex, raw[index] == " " || raw[index] == "\t" {
                    index = raw.index(after: index)
                }
                ranges.append(begin..<index)
                continue
            }
            if let afterCode = endOfCSI(raw, from: index) {
                index = afterCode
                continue
            }
            break
        }
        return ranges
    }

    /// The index just after a CSI sequence starting at `index`, if one is there.
    private static func endOfCSI(_ raw: String, from index: String.Index) -> String.Index? {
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

    private static func merged(_ ranges: [Range<String.Index>]) -> [Range<String.Index>] {
        let ordered = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var result: [Range<String.Index>] = []
        for range in ordered {
            guard let last = result.last else {
                result.append(range)
                continue
            }
            if last.upperBound >= range.lowerBound {
                let upper = max(last.upperBound, range.upperBound)
                result[result.count - 1] = last.lowerBound..<upper
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// `<30h 100m 97v>` or `<-9h 102m 113v MORTALLY WOUNDED>`. Spaces optional
    /// around the brackets. A leading minus belongs to that count. Words before
    /// `>` are the condition (`fighting`, `STUNNED`, `MORTALLY WOUNDED`).
    private static let promptExpression: NSRegularExpression = {
        let pattern = #"<\s*(-?\d+)h\s+(-?\d+)m\s+(-?\d+)v([^<>]*)>"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    /// Plain text plus the original index of each plain character.
    /// Plain text with ANSI removed. Used to pair raid and IM banner lines.
    static func strippingANSIText(_ raw: String) -> String {
        strippingANSI(raw).0
    }

    private static func strippingANSI(_ raw: String) -> (String, [String.Index]) {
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
            index = raw.index(after: index)
        }
        return (plain, map)
    }

    /// Maps a range of `plain` back onto `raw`, including any ANSI that sat
    /// between those characters.
    private static func originalRange(
        of plainRange: Range<String.Index>,
        in plain: String,
        map: [String.Index],
        raw: String
    ) -> Range<String.Index>? {
        let start = plain.distance(from: plain.startIndex, to: plainRange.lowerBound)
        let end = plain.distance(from: plain.startIndex, to: plainRange.upperBound)
        guard start >= 0, end > start, end <= map.count else { return nil }
        let lower = map[start]
        let upper = raw.index(after: map[end - 1])
        return lower..<upper
    }
}

/// One `EXITS_LONG` room listing (`environment exits long_on`).
/// Nil on the session means no listing has been read yet, so every compass
/// letter stays available. `Obvious exits: none.` stores north, south, east,
/// west, up, and down as `.dark`. The scrollback is never edited.
///
/// The game prints a header and then one line per exit, with the dash in a
/// fixed column. A closed door's destination is the keyword in parentheses,
/// as in `(portcullis)`. An open exit into an unlit room prints
/// `(too dark to tell)`, optionally followed by an immortal suffix such as
/// ` [vid]` or ` (hidden)`. Darkness belongs to that exit alone.
///
/// ```
/// Obvious exits:
/// North  - (portcullis)
/// East   - Ye Olde Reading Room
/// West   - Ye Olde Common Room
/// South  - The Temple Square
/// ```
///
/// `Up` and `Down` use the same column (`Up     - ...`, `Down   - ...`).
struct RoomExitListing: Equatable {
    enum Door: Equatable {
        case open
        case closed
        /// Open exit into an unlit room, printed as `(too dark to tell)`, or
        /// every direction when the listing names none.
        case dark
    }

    /// Keys are the move commands: `north`, `south`, `east`, `west`, `up`, `down`.
    /// A missing key is a direction the listing did not name.
    var doors: [String: Door]

    func door(for command: String) -> Door? {
        doors[command]
    }
}

/// Reads long-exit lines out of game text. ANSI is ignored. The string passed
/// in is not modified, and nothing here is written back onto a transcript line.
struct RoomExitScan {
    /// Last listing committed by an exit line or `Obvious exits: none.`. A
    /// header by itself leaves this alone so the previous room stays up until
    /// the new lines arrive.
    private(set) var listing: RoomExitListing?
    private var collecting = false
    private var doors: [String: RoomExitListing.Door] = [:]

    mutating func reset() {
        listing = nil
        collecting = false
        doors = [:]
    }

    /// `raw` may hold several server lines. ANSI around the words is skipped.
    mutating func consume(_ raw: String) {
        let plain = Self.plain(raw)
        for piece in plain.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            consumeLine(piece.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private mutating func consumeLine(_ line: String) {
        if line.isEmpty { return }
        if Self.isHeader(line) {
            collecting = true
            doors = [:]
            return
        }
        // `Obvious exits: none.` is the whole listing on one line, so it
        // commits with no header open. `None.` still commits only while one is.
        if Self.isNone(line), collecting || Self.isEmptyExitsLine(line) {
            noteNoExits()
            return
        }
        guard collecting else { return }
        if let exit = Self.exit(on: line) {
            doors[exit.command] = exit.door
            listing = RoomExitListing(doors: doors)
            return
        }
        collecting = false
    }

    /// `Obvious exits:` on its own line, as `EXITS_LONG` prints it.
    private static func isHeader(_ line: String) -> Bool {
        line.compare("Obvious exits:", options: [.caseInsensitive]) == .orderedSame
    }

    /// The game's empty exit list, after the ANSI strip and trim.
    /// `exitsLong` appends `none.` to `Obvious exits: `, and `exitsShort`
    /// appends ` none.` to `Obvious exits:`. Both are this one line.
    private static func isEmptyExitsLine(_ line: String) -> Bool {
        line.compare("Obvious exits: none.", options: [.caseInsensitive]) == .orderedSame
    }

    /// A listing that names no direction: the one-line empty list, or
    /// `None.` on the line after a header.
    private static func isNone(_ line: String) -> Bool {
        if isEmptyExitsLine(line) { return true }
        let folded = line.lowercased()
        return folded == "none" || folded == "none."
    }

    /// No direction was named. Every compass command is dark until a later
    /// listing replaces this one. The transcript text is left as it was.
    private mutating func noteNoExits() {
        collecting = false
        var darkened: [String: RoomExitListing.Door] = [:]
        for command in Self.directionCommands {
            darkened[command] = .dark
        }
        doors = darkened
        listing = RoomExitListing(doors: darkened)
    }

    /// `North  - (portcullis)`, `East   - Ye Olde Reading Room`, or
    /// `North  - (too dark to tell)`. The direction word, then whitespace,
    /// a hyphen, whitespace, and the destination. A destination that is
    /// `(too dark to tell)`, or starts with that phrase, is an open exit
    /// into an unlit room. That check comes before the parentheses rule,
    /// so an immortal suffix does not turn it into a door. Parentheses
    /// around any other whole destination are a closed door.
    private static func exit(on line: String) -> (command: String, door: RoomExitListing.Door)? {
        let folded = line.lowercased()
        for command in directionCommands {
            guard folded.hasPrefix(command) else { continue }
            let nameEnd = line.index(line.startIndex, offsetBy: command.count)
            guard nameEnd < line.endIndex, line[nameEnd].isWhitespace else { continue }
            var rest = line[nameEnd...].drop(while: \.isWhitespace)
            guard rest.first == "-" else { continue }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            let destination = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            guard destination.isEmpty == false else { continue }
            let foldedDestination = destination.lowercased()
            if foldedDestination == tooDarkToTell || foldedDestination.hasPrefix(tooDarkToTell) {
                return (command, .dark)
            }
            let closed = destination.first == "(" && destination.last == ")"
            return (command, closed ? .closed : .open)
        }
        return nil
    }

    /// Open exit into an unlit room. An immortal suffix may follow this phrase.
    private static let tooDarkToTell = "(too dark to tell)"

    private static let directionCommands = ["north", "south", "east", "west", "up", "down"]

    /// Visible characters. CSI color sequences are dropped, matching the
    /// prompt parser. Every other character is kept, in order.
    private static func plain(_ raw: String) -> String {
        var plain = ""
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
            index = raw.index(after: index)
        }
        return plain
    }
}

/// One creation step's info block. `lines` is the plain `info`, unchanged.
/// `ansiLines` is `infoAnsi` when the server sent it. The view draws the
/// rule between sections; nothing here is written into the line text.
struct CreateLogSection: Equatable {
    let lines: [String]
    let ansiLines: [String]?
}

/// One screen in `POST /v1/create`. `info` is either a string of lines or an
/// array of lines. `options` are strings or `{value, label}` objects.
/// A confirm step with no options is answered with yes/no.
struct CreateStep: Decodable {
    let kind: String
    let label: String
    let info: [String]
    /// Raw ANSI for `info`, split the same way. Older servers omit it.
    let infoAnsi: [String]?
    let options: [CreateOption]
    var error: String?
    let email: String?

    private enum CodingKeys: String, CodingKey {
        case kind, label, info, infoAnsi, options, error, email
    }

    var normalizedKind: String {
        kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var isPassword: Bool { normalizedKind == "password" }
    var isText: Bool { normalizedKind == "text" }
    var isConfirm: Bool { normalizedKind == "confirm" }

    /// Radios for this step. Confirm synthesizes yes/no when the server sends none.
    var choices: [CreateOption] {
        if options.isEmpty, isConfirm {
            return [
                CreateOption(value: "yes", label: "yes"),
                CreateOption(value: "no", label: "no")
            ]
        }
        return options
    }

    /// Changes when the question changes. An `error` update does not, so a
    /// rejected password keeps what the player typed.
    var signature: String {
        let values = options.map(\.value).joined(separator: "\u{1e}")
        return "\(normalizedKind)\u{1e}\(label)\u{1e}\(values)"
    }

    /// Dialog title. The address on the step wins; the address from the form is the fallback.
    func passwordPrompt(fallbackEmail: String) -> String {
        let fromStep = email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let address = fromStep.isEmpty
            ? fallbackEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            : fromStep
        return "Please enter the password sent to \(address)"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
        guard kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "missing kind"
            )
        }
        self.kind = kind
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        info = Self.decodeInfo(container)
        infoAnsi = Self.decodeInfoAnsi(container)
        options = Self.decodeOptions(container)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        email = try container.decodeIfPresent(String.self, forKey: .email)
    }

    static func decodeJSON(_ object: Any) -> CreateStep? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(CreateStep.self, from: data)
    }

    private static func decodeInfo(_ container: KeyedDecodingContainer<CodingKeys>) -> [String] {
        if let lines = try? container.decode([String].self, forKey: .info) {
            return lines
        }
        if let text = try? container.decode(String.self, forKey: .info) {
            return splitLines(text)
        }
        return []
    }

    /// `decodeIfPresent` for `[String]`. Missing, null, or any other shape is
    /// nil, so a step without the field still decodes and the log stays plain.
    private static func decodeInfoAnsi(_ container: KeyedDecodingContainer<CodingKeys>) -> [String]? {
        guard container.contains(.infoAnsi) else { return nil }
        if (try? container.decodeNil(forKey: .infoAnsi)) == true { return nil }
        return try? container.decode([String].self, forKey: .infoAnsi)
    }

    private static func decodeOptions(_ container: KeyedDecodingContainer<CodingKeys>) -> [CreateOption] {
        (try? container.decode([CreateOption].self, forKey: .options)) ?? []
    }

    /// Splits on LF or CRLF and drops a trailing empty piece from a final newline.
    /// Spaces inside a line stay. `\r\n` is one Swift grapheme, so this walks scalars.
    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            if scalar == "\r" || scalar == "\n" {
                if scalar == "\r", next < scalars.endIndex, scalars[next] == "\n" {
                    index = scalars.index(after: next)
                } else {
                    index = next
                }
                lines.append(current)
                current = ""
                continue
            }
            current.unicodeScalars.append(scalar)
            index = next
        }
        lines.append(current)
        if lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines
    }
}

struct CreateOption: Decodable {
    var value: String
    var label: String

    private enum CodingKeys: String, CodingKey {
        case value, label, text
    }

    init(value: String, label: String) {
        self.value = value
        self.label = label
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let text = try? single.decode(String.self) {
            value = text
            label = text
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let value = try container.decodeIfPresent(String.self, forKey: .value)
        let label = try container.decodeIfPresent(String.self, forKey: .label)
        let text = try container.decodeIfPresent(String.self, forKey: .text)
        let resolvedValue = value ?? text ?? label ?? ""
        let resolvedLabel = label ?? text ?? value ?? ""
        guard resolvedValue.isEmpty == false || resolvedLabel.isEmpty == false else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: container.codingPath, debugDescription: "empty option")
            )
        }
        self.value = resolvedValue.isEmpty ? resolvedLabel : resolvedValue
        self.label = resolvedLabel.isEmpty ? self.value : resolvedLabel
    }
}

/// Nilgiri-Raid #26. The big `YOU ARE DEAD!`, `+N XP!` and `LEVEL!` banners
/// now play in the 3D raid view when the line arrives there. The same MUD
/// output also reaches the IM text session, so the text view must not flash
/// those lines again, whether they arrive while the raid is open, when the
/// player returns to chat, or in a resume catch-up.
///
/// Raid and IM lines are paired per visible line, in either arrival order:
/// - the raid shows a banner line first: it is owed to the IM copy, which is
///   suppressed when it arrives;
/// - the IM copy arrives first while the raid view is open: its banner is
///   held back and the raid's later copy is not owed.
/// Normal text play is unchanged: nothing is suppressed unless the raid view
/// showed that line, or the raid view is open.
@MainActor
final class RaidBannerLedger {
    static let shared = RaidBannerLedger()

    /// Banner lines the raid showed whose IM copy has not arrived yet.
    private var owedByIM: [String: Int] = [:]
    /// Banner lines the IM session held back while the raid was open, before
    /// the raid view showed them.
    private var heldByIM: [String: Int] = [:]
    /// The 3D raid view is on screen.
    private(set) var raidPresented = false

    func setRaidPresented(_ presented: Bool) {
        raidPresented = presented
        if presented == false {
            // Lines held back during the raid were never shown by the raid if
            // the raid copy never came; they are simply not replayed later.
            heldByIM.removeAll()
        }
    }

    /// Visible text used to pair a raid log line with its IM copy: ANSI and
    /// any HMV prompt removed, trimmed, lowercased.
    static func key(_ raw: String) -> String {
        HMVPrompt.strippingANSIText(HMVPrompt.strip(raw).text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    static func pieces(_ raw: String) -> [String] {
        raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    /// The raid view is about to show `line`. Returns the banner words to play
    /// in the raid, in order: `YOU ARE DEAD!`, `LEVEL!`, `+N XP!`.
    func raidShows(_ line: String) -> [String] {
        var banners: [String] = []
        for piece in Self.pieces(line) {
            var words: [String] = []
            if HMVPrompt.announcesDeath(piece) {
                words.append("YOU ARE DEAD!")
            }
            words.append(contentsOf: HMVPrompt.progressBanners(in: piece))
            guard words.isEmpty == false else { continue }
            banners.append(contentsOf: words)
            let key = Self.key(piece)
            if let held = heldByIM[key], held > 0 {
                heldByIM[key] = held - 1
            } else {
                owedByIM[key, default: 0] += 1
            }
        }
        return banners
    }

    /// A live IM line announces death. True when the text view should not flash it.
    func suppressIMDeath(_ text: String) -> Bool {
        var suppress = false
        for piece in Self.pieces(HMVPrompt.strip(text).text) where HMVPrompt.announcesDeath(piece) {
            if imBannerLine(Self.key(piece)) { suppress = true }
        }
        return suppress
    }

    /// A live IM prompt says DEAD without the death sentence on this line.
    /// Held back while the raid view is open or while a raid death is still
    /// owed to its IM copy. Does not consume the owed death: the sentence
    /// that follows does.
    func suppressIMPromptDeath() -> Bool {
        if raidPresented { return true }
        return owedByIM.contains { key, count in
            count > 0 && HMVPrompt.announcesDeath(key)
        }
    }

    /// Live IM award banners for `text`, minus the ones the raid already showed
    /// or will show.
    func filterIMProgress(_ text: String) -> [String] {
        var kept: [String] = []
        for piece in Self.pieces(HMVPrompt.strip(text).text) {
            let words = HMVPrompt.progressBanners(in: piece)
            guard words.isEmpty == false else { continue }
            if imBannerLine(Self.key(piece)) == false {
                kept.append(contentsOf: words)
            }
        }
        return kept
    }

    private func imBannerLine(_ key: String) -> Bool {
        if let owed = owedByIM[key], owed > 0 {
            owedByIM[key] = owed - 1
            return true
        }
        if raidPresented {
            heldByIM[key, default: 0] += 1
            return true
        }
        return false
    }

    func reset() {
        owedByIM.removeAll()
        heldByIM.removeAll()
        raidPresented = false
    }
}
