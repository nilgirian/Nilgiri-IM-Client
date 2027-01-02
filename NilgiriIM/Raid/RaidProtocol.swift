import Foundation

// MARK: - Shared wire types

struct RaidMapDTO: Codable, Equatable {
    var length: Double
    var width: Double
    var heightCap: Double
    var mapId: String?

    enum CodingKeys: String, CodingKey {
        case length, width
        case heightCap = "height_cap"
        case mapId = "map_id"
    }
}

struct RaidPointDTO: Codable, Equatable {
    var x: Double
    var z: Double
}

struct RaidEntityDTO: Codable, Equatable {
    var id: String
    var kind: String
    var label: String
    var keyword: String?
    var x: Double
    var y: Double
    var z: Double
    var facing: Double
    var radius: Double
    var height: Double
    var modelId: String
    var animState: String
    var flags: [String]
    var hp: Double?
    var maxHp: Double?
    var mana: Double?
    var maxMana: Double?
    var mv: Double?
    var maxMv: Double?
    var vnum: Int?
    var sex: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, label, keyword, x, y, z, facing, radius, height, flags, hp, mana, mv, vnum, sex
        case modelId = "model_id"
        case animState = "anim_state"
        case maxHp = "max_hp"
        case maxMana = "max_mana"
        case maxMv = "max_mv"
    }

    init(
        id: String,
        kind: String,
        label: String,
        keyword: String? = nil,
        x: Double,
        y: Double,
        z: Double,
        facing: Double,
        radius: Double,
        height: Double,
        modelId: String,
        animState: String,
        flags: [String],
        hp: Double? = nil,
        maxHp: Double? = nil,
        mana: Double? = nil,
        maxMana: Double? = nil,
        mv: Double? = nil,
        maxMv: Double? = nil,
        vnum: Int? = nil,
        sex: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.keyword = keyword
        self.x = x
        self.y = y
        self.z = z
        self.facing = facing
        self.radius = radius
        self.height = height
        self.modelId = modelId
        self.animState = animState
        self.flags = flags
        self.hp = hp
        self.maxHp = maxHp
        self.mana = mana
        self.maxMana = maxMana
        self.mv = mv
        self.maxMv = maxMv
        self.vnum = vnum
        self.sex = sex
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        keyword = try container.decodeIfPresent(String.self, forKey: .keyword)
        x = try container.decode(Double.self, forKey: .x)
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0
        z = try container.decode(Double.self, forKey: .z)
        facing = try container.decodeIfPresent(Double.self, forKey: .facing) ?? 0
        radius = try container.decode(Double.self, forKey: .radius)
        height = try container.decodeIfPresent(Double.self, forKey: .height) ?? 1
        modelId = try container.decodeIfPresent(String.self, forKey: .modelId) ?? ""
        animState = try container.decodeIfPresent(String.self, forKey: .animState) ?? "idle"
        flags = try container.decodeIfPresent([String].self, forKey: .flags) ?? []
        hp = try container.decodeIfPresent(Double.self, forKey: .hp)
        maxHp = try container.decodeIfPresent(Double.self, forKey: .maxHp)
        mana = try container.decodeIfPresent(Double.self, forKey: .mana)
        maxMana = try container.decodeIfPresent(Double.self, forKey: .maxMana)
        mv = try container.decodeIfPresent(Double.self, forKey: .mv)
        maxMv = try container.decodeIfPresent(Double.self, forKey: .maxMv)
        vnum = try container.decodeIfPresent(Int.self, forKey: .vnum)
        sex = try container.decodeIfPresent(String.self, forKey: .sex)
    }

    func asEntity() -> RaidEntity {
        RaidEntity(
            id: id,
            kind: RaidEntityKind(rawValue: kind) ?? .obstacle,
            label: label,
            keyword: keyword,
            x: x,
            y: RaidMath.clampHeight(y),
            z: z,
            facing: facing,
            radius: radius,
            height: RaidMath.clampColliderHeight(height),
            modelId: modelId,
            animState: Self.parseAnimState(animState),
            flags: flags,
            hp: hp,
            maxHp: maxHp,
            mana: mana,
            maxMana: maxMana,
            mv: mv,
            maxMv: maxMv,
            vnum: vnum,
            sex: sex
        )
    }

    private static func parseAnimState(_ raw: String) -> RaidAnimState {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = RaidAnimState(rawValue: normalized) {
            return exact
        }
        switch normalized {
        case "melee", "fight", "fighting":
            return .attack
        default:
            return .idle
        }
    }

    static func from(_ entity: RaidEntity) -> RaidEntityDTO {
        RaidEntityDTO(
            id: entity.id,
            kind: entity.kind.rawValue,
            label: entity.label,
            keyword: entity.keyword,
            x: entity.x,
            y: entity.y,
            z: entity.z,
            facing: entity.facing,
            radius: entity.radius,
            height: entity.height,
            modelId: entity.modelId,
            animState: entity.animState.rawValue,
            flags: entity.flags,
            hp: entity.hp,
            maxHp: entity.maxHp,
            mana: entity.mana,
            maxMana: entity.maxMana,
            mv: entity.mv,
            maxMv: entity.maxMv,
            vnum: entity.vnum,
            sex: entity.sex
        )
    }
}

// MARK: - Outbound

struct RaidAuthMessage: Codable, Equatable {
    var type: String = "auth"
    var token: String
    var raidId: String? = nil
    var playerName: String? = nil
    var joinToken: String? = nil

    enum CodingKeys: String, CodingKey {
        case type, token
        case raidId = "raid_id"
        case playerName = "player_name"
        case joinToken = "join_token"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(token, forKey: .token)
        try container.encodeIfPresent(raidId, forKey: .raidId)
        try container.encodeIfPresent(playerName, forKey: .playerName)
        try container.encodeIfPresent(joinToken ?? token, forKey: .joinToken)
    }
}

struct RaidMoveMessage: Codable, Equatable {
    var type: String = "move"
    var dx: Double
    var dz: Double
    var facing: Double?
    /// Optional client stop position, sent only with a stop (dx = dz = 0). Omitted when nil.
    var x: Double? = nil
    var z: Double? = nil
}

struct RaidTargetMessage: Codable, Equatable {
    var type: String = "target"
    var entityId: String

    enum CodingKeys: String, CodingKey {
        case type
        case entityId = "entity_id"
    }
}

struct RaidActionMessage: Codable, Equatable {
    var type: String = "action"
    var kind: String
    var targetId: String?
    var spell: String?
    var aoe: Bool?
    var verb: String?
    var text: String?

    enum CodingKeys: String, CodingKey {
        case type, kind, spell, aoe, verb, text
        case targetId = "target_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(targetId, forKey: .targetId)
        try container.encodeIfPresent(spell, forKey: .spell)
        try container.encodeIfPresent(aoe, forKey: .aoe)
        try container.encodeIfPresent(verb, forKey: .verb)
        try container.encodeIfPresent(text, forKey: .text)
    }
}

struct RaidPingMessage: Codable, Equatable {
    var type: String = "ping"
    var t: Double?
}

// MARK: - Inbound

struct RaidInitMessage: Codable, Equatable {
    var type: String
    var raidId: String
    var roomId: Int
    var selfId: String
    var initiatorId: String
    var map: RaidMapDTO
    var start: RaidPointDTO
    var tickHz: Double
    var entities: [RaidEntityDTO]
    var walkSpeed: Double? = nil
    var mobWalkSpeed: Double? = nil

    enum CodingKeys: String, CodingKey {
        case type, map, start, entities
        case raidId = "raid_id"
        case roomId = "room_id"
        case selfId = "self_id"
        case initiatorId = "initiator_id"
        case tickHz = "tick_hz"
        case walkSpeed = "walk_speed_ft_s"
        case mobWalkSpeed = "mob_walk_speed_ft_s"
    }
}

struct RaidStateTickMessage: Codable, Equatable {
    var type: String
    var raidId: String
    var tick: Int
    var t: Double
    var entities: [RaidEntityDTO]

    enum CodingKeys: String, CodingKey {
        case type, tick, t, entities
        case raidId = "raid_id"
    }
}

struct RaidEventMessage: Codable, Equatable {
    var type: String
    var kind: String
    var sourceId: String?
    var targetId: String?
    var playerId: String?
    /// `death` events name the fallen entity here.
    var entityId: String?
    var spell: String?
    var radius: Double?
    var hitIds: [String]?
    var blockedIds: [String]?
    var code: String?
    var message: String?
    var graceMs: Int?

    enum CodingKeys: String, CodingKey {
        case type, kind, spell, radius, code, message
        case sourceId = "source_id"
        case targetId = "target_id"
        case playerId = "player_id"
        case entityId = "entity_id"
        case hitIds = "hit_ids"
        case blockedIds = "blocked_ids"
        case graceMs = "grace_ms"
    }
}

struct RaidTextMessage: Codable, Equatable {
    var type: String
    var lines: [String]
}

struct RaidEndMessage: Codable, Equatable {
    var type: String
    var reason: String
    var raidId: String?
    var returnRoomId: Int?
    var code: String?

    enum CodingKeys: String, CodingKey {
        case type, reason, code, room
        case raidId = "raid_id"
        case returnRoomId = "return_room_id"
    }

    init(type: String, reason: String, raidId: String? = nil, returnRoomId: Int? = nil, code: String? = nil) {
        self.type = type
        self.reason = reason
        self.raidId = raidId
        self.returnRoomId = returnRoomId
        self.code = code
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "raid_end"
        let decodedReason = try container.decodeIfPresent(String.self, forKey: .reason)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        reason = decodedReason.isEmpty ? "ended" : decodedReason
        raidId = try container.decodeIfPresent(String.self, forKey: .raidId)
        returnRoomId = try container.decodeIfPresent(Int.self, forKey: .returnRoomId)
            ?? container.decodeIfPresent(Int.self, forKey: .room)
        code = try container.decodeIfPresent(String.self, forKey: .code)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(reason, forKey: .reason)
        try container.encodeIfPresent(raidId, forKey: .raidId)
        try container.encodeIfPresent(returnRoomId, forKey: .returnRoomId)
        try container.encodeIfPresent(code, forKey: .code)
    }
}

struct RaidPongMessage: Codable, Equatable {
    var type: String
    var t: Double?
}

struct RaidHitDTO: Codable, Equatable {
    var sourceId: String?
    var targetId: String?
    var damage: Double?
    var hit: Bool?

    enum CodingKeys: String, CodingKey {
        case sourceId = "source_id"
        case targetId = "target_id"
        case damage, hit
    }
}

struct RaidCombatResultMessage: Codable, Equatable {
    var type: String = "combat_result"
    var raidId: String?
    var hits: [RaidHitDTO] = []
    var deaths: [String] = []
    var message: String?

    enum CodingKeys: String, CodingKey {
        case type, hits, deaths, message
        case raidId = "raid_id"
    }

    init(type: String = "combat_result", raidId: String? = nil, hits: [RaidHitDTO] = [], deaths: [String] = [], message: String? = nil) {
        self.type = type
        self.raidId = raidId
        self.hits = hits
        self.deaths = deaths
        self.message = message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "combat_result"
        raidId = try container.decodeIfPresent(String.self, forKey: .raidId)
        hits = try container.decodeIfPresent([RaidHitDTO].self, forKey: .hits) ?? []
        deaths = try container.decodeIfPresent([String].self, forKey: .deaths) ?? []
        message = try container.decodeIfPresent(String.self, forKey: .message)
    }
}

struct RaidSpellResultMessage: Codable, Equatable {
    var type: String = "spell_result"
    var raidId: String?
    var spell: String?
    var sourceId: String?
    var targetIds: [String] = []
    var message: String?

    enum CodingKeys: String, CodingKey {
        case type, spell, message
        case raidId = "raid_id"
        case sourceId = "source_id"
        case targetIds = "target_ids"
    }

    init(type: String = "spell_result", raidId: String? = nil, spell: String? = nil, sourceId: String? = nil, targetIds: [String] = [], message: String? = nil) {
        self.type = type
        self.raidId = raidId
        self.spell = spell
        self.sourceId = sourceId
        self.targetIds = targetIds
        self.message = message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "spell_result"
        raidId = try container.decodeIfPresent(String.self, forKey: .raidId)
        spell = try container.decodeIfPresent(String.self, forKey: .spell)
        sourceId = try container.decodeIfPresent(String.self, forKey: .sourceId)
        targetIds = try container.decodeIfPresent([String].self, forKey: .targetIds) ?? []
        message = try container.decodeIfPresent(String.self, forKey: .message)
    }
}

struct RaidCommandResultMessage: Codable, Equatable {
    var type: String = "command_result"
    var raidId: String?
    var ok: Bool?
    var text: String?

    enum CodingKeys: String, CodingKey {
        case type, ok, text
        case raidId = "raid_id"
    }
}

enum RaidInbound: Equatable {
    case raidInit(RaidInitMessage)
    case stateTick(RaidStateTickMessage)
    case event(RaidEventMessage)
    case text(RaidTextMessage)
    case raidEnd(RaidEndMessage)
    case pong(RaidPongMessage)
    case combatResult(RaidCombatResultMessage)
    case spellResult(RaidSpellResultMessage)
    case commandResult(RaidCommandResultMessage)
}

enum RaidProtocolError: Error, Equatable {
    case invalidJSON
    case missingType
    case unknownType(String)
}

enum RaidWire {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder = JSONDecoder()

    static func encode<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw RaidProtocolError.invalidJSON
        }
        return text
    }

    static func decodeInbound(_ text: String) throws -> RaidInbound {
        guard let data = text.data(using: .utf8) else {
            throw RaidProtocolError.invalidJSON
        }
        return try decodeInbound(data)
    }

    static func decodeInbound(_ data: Data) throws -> RaidInbound {
        let object: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw RaidProtocolError.invalidJSON
            }
            object = parsed
        } catch {
            throw RaidProtocolError.invalidJSON
        }
        guard let type = object["type"] as? String else {
            throw RaidProtocolError.missingType
        }
        switch type {
        case "raid_init":
            return .raidInit(try decoder.decode(RaidInitMessage.self, from: data))
        case "state_tick":
            return .stateTick(try decoder.decode(RaidStateTickMessage.self, from: data))
        case "event":
            return .event(try decoder.decode(RaidEventMessage.self, from: data))
        case "text":
            return .text(try decoder.decode(RaidTextMessage.self, from: data))
        case "raid_end", "raid_ended":
            return .raidEnd(try decoder.decode(RaidEndMessage.self, from: data))
        case "pong":
            return .pong(try decoder.decode(RaidPongMessage.self, from: data))
        case "combat_result":
            return .combatResult(try decoder.decode(RaidCombatResultMessage.self, from: data))
        case "spell_result":
            return .spellResult(try decoder.decode(RaidSpellResultMessage.self, from: data))
        case "command_result":
            return .commandResult(try decoder.decode(RaidCommandResultMessage.self, from: data))
        default:
            throw RaidProtocolError.unknownType(type)
        }
    }

    static func websocketURL(host: String, port: Int = 4101) -> URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        if trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://") {
            return URL(string: trimmed)
        }
        return URL(string: "ws://\(trimmed):\(port)")
    }
}

// MARK: - IM handoff

/// `NILGIRI-RAID` line from Neo-Nilgiri. The JSON after the prefix is a
/// `raid_handoff` payload: `raid_id`, `room_id` (or `room`), `ws_url`,
/// `join_token`, and optional `player_id`.
struct RaidHandoffPayload: Equatable {
    static let prefix = "NILGIRI-RAID "

    var raidId: String
    var roomId: Int
    var wsURL: String
    var joinToken: String
    var playerId: String?

    var dedupeKey: String { "\(raidId)\u{1e}\(joinToken)" }

    /// True when the visible line is a raid control line, even if the JSON is incomplete.
    static func isControlLine(_ raw: String, kind: String = "") -> Bool {
        if kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "raid" {
            return true
        }
        return visibleText(raw).hasPrefix(prefix)
    }

    /// Parse a transcript / SSE line. ANSI, surrounding space, and a trailing
    /// CR/LF are ignored. Non-handoff lines return nil.
    static func parse(line raw: String) -> RaidHandoffPayload? {
        let visible = visibleText(raw)
        guard visible.hasPrefix(prefix) else { return nil }
        let json = String(visible.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let type = (object["type"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard type == "raid_handoff" else { return nil }
        guard let raidId = stringValue(object["raid_id"]), raidId.isEmpty == false else { return nil }
        guard let roomId = intValue(object["room_id"]) ?? intValue(object["room"]) else { return nil }
        guard let wsURL = stringValue(object["ws_url"]), wsURL.isEmpty == false else { return nil }
        guard let joinToken = stringValue(object["join_token"]), joinToken.isEmpty == false else { return nil }
        let playerId = stringValue(object["player_id"])
        return RaidHandoffPayload(
            raidId: raidId,
            roomId: roomId,
            wsURL: wsURL,
            joinToken: joinToken,
            playerId: playerId?.isEmpty == false ? playerId : nil
        )
    }

    /// When the MUD advertised localhost but this phone is talking to a remote
    /// IM host, keep the handoff port and path and swap in that IM host.
    /// An explicit remote `ws_url` is used as sent.
    func resolvedWebSocketURL(connectedIMHost: String?) -> URL? {
        let trimmed = wsURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        guard var components = URLComponents(string: trimmed) else {
            return RaidWire.websocketURL(host: trimmed)
        }
        let advertised = (components.host ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let connected = (connectedIMHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isLoopback(advertised), connected.isEmpty == false, Self.isLoopback(connected) == false {
            components.host = connected
        }
        if components.scheme == nil || components.scheme?.isEmpty == true {
            components.scheme = "ws"
        }
        return components.url ?? RaidWire.websocketURL(host: trimmed)
    }

    static func isLoopback(_ host: String) -> Bool {
        let folded = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return folded == "127.0.0.1" || folded == "localhost" || folded == "::1" || folded == "[::1]"
    }

    private static func visibleText(_ raw: String) -> String {
        Ansi.plain(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stringValue(_ raw: Any?) -> String? {
        if let text = raw as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let number = raw as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let text = raw as? String {
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
