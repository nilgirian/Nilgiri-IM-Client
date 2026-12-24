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

    enum CodingKeys: String, CodingKey {
        case id, kind, label, x, y, z, facing, radius, height, flags, hp, mana, mv, vnum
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
        vnum: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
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
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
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
    }

    func asEntity() -> RaidEntity {
        RaidEntity(
            id: id,
            kind: RaidEntityKind(rawValue: kind) ?? .obstacle,
            label: label,
            x: x,
            y: RaidMath.clampHeight(y),
            z: z,
            facing: facing,
            radius: radius,
            height: RaidMath.clampColliderHeight(height),
            modelId: modelId,
            animState: RaidAnimState(rawValue: animState) ?? .idle,
            flags: flags,
            hp: hp,
            maxHp: maxHp,
            mana: mana,
            maxMana: maxMana,
            mv: mv,
            maxMv: maxMv,
            vnum: vnum
        )
    }

    static func from(_ entity: RaidEntity) -> RaidEntityDTO {
        RaidEntityDTO(
            id: entity.id,
            kind: entity.kind.rawValue,
            label: entity.label,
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
            vnum: entity.vnum
        )
    }
}

// MARK: - Outbound

struct RaidAuthMessage: Codable, Equatable {
    var type: String = "auth"
    var token: String
}

struct RaidMoveMessage: Codable, Equatable {
    var type: String = "move"
    var dx: Double
    var dz: Double
    var facing: Double?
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

    enum CodingKeys: String, CodingKey {
        case type, map, start, entities
        case raidId = "raid_id"
        case roomId = "room_id"
        case selfId = "self_id"
        case initiatorId = "initiator_id"
        case tickHz = "tick_hz"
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
        case type, reason, code
        case raidId = "raid_id"
        case returnRoomId = "return_room_id"
    }
}

struct RaidPongMessage: Codable, Equatable {
    var type: String
    var t: Double?
}

enum RaidInbound: Equatable {
    case raidInit(RaidInitMessage)
    case stateTick(RaidStateTickMessage)
    case event(RaidEventMessage)
    case text(RaidTextMessage)
    case raidEnd(RaidEndMessage)
    case pong(RaidPongMessage)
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
        case "raid_end":
            return .raidEnd(try decoder.decode(RaidEndMessage.self, from: data))
        case "pong":
            return .pong(try decoder.decode(RaidPongMessage.self, from: data))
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
