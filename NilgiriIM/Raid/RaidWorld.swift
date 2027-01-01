import Foundation

enum RaidEntityKind: String, Codable, Equatable {
    case player
    case mob
    case item
    case obstacle
    case corpse
}

enum RaidAnimState: String, Codable, Equatable {
    case idle
    case walk
    case attack
    case cast
    case stun
    case stone
    case death
}

enum RaidFlag {
    static let petrified = "petrified"
    static let dead = "dead"
    static let stunned = "stunned"
    static let gettable = "gettable"
    static let interactive = "interactive"
    static let looted = "looted"
    static let boss = "boss"
    static let initiator = "initiator"
}

/// Logical collider plus presentation metadata. Matches `PROTOCOL.md` Section 1.1.
struct RaidEntity: Equatable, Identifiable {
    var id: String
    var kind: RaidEntityKind
    var label: String
    /// Targetable MUD keyword (`fido`, `spider`). Nil falls back to the last word of `label`.
    var keyword: String?
    var x: Double
    var y: Double
    var z: Double
    var facing: Double
    var radius: Double
    var height: Double
    var modelId: String
    var animState: RaidAnimState
    var flags: [String]
    var hp: Double?
    var maxHp: Double?
    var mana: Double?
    var maxMana: Double?
    var mv: Double?
    var maxMv: Double?
    var vnum: Int?
    /// `male` | `female` | `neutral` from the raid server (Nilgiri-Raid PR #16). Players and player corpses only.
    var sex: String? = nil

    var isPetrified: Bool { flags.contains(RaidFlag.petrified) }
    var isDead: Bool { flags.contains(RaidFlag.dead) }
    var isStunned: Bool { flags.contains(RaidFlag.stunned) }
    var isGettable: Bool { flags.contains(RaidFlag.gettable) }
    var isInteractive: Bool { flags.contains(RaidFlag.interactive) }
    var isLooted: Bool { flags.contains(RaidFlag.looted) }
    var isBoss: Bool { flags.contains(RaidFlag.boss) }
    var isInitiator: Bool { flags.contains(RaidFlag.initiator) }
    var isBox: Bool { kind == .item || kind == .obstacle || kind == .corpse }
    /// `2×2 ft` items and fixtures. Corpses lie on the floor and do not block walking.
    var isSolidBox: Bool { kind == .item || kind == .obstacle }
    /// Live players and mobs occupy a solid cylinder of `radius`. Dead bodies do not.
    var isSolidCharacter: Bool {
        (kind == .player || kind == .mob) && isDead == false && kind != .corpse
    }
    var isFallen: Bool { isDead || kind == .corpse }
    var isPlayerCorpse: Bool {
        kind == .corpse && (id.hasPrefix("corpse-player") || modelId.contains("player") || sex != nil)
    }
    var movementLocked: Bool { isPetrified || isDead || isStunned }
    /// Hot-button / typed-command target word. Prefers `keyword`, then the last word of `label`.
    var targetKeyword: String {
        let trimmed = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty == false {
            return trimmed
        }
        return RaidWorld.lastWord(label)
    }

    /// True when a typed name matches the full label, the keyword, or the last word of the label.
    func matchesCommandName(_ name: String) -> Bool {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.isEmpty == false else { return false }
        if label.lowercased() == needle { return true }
        if targetKeyword.lowercased() == needle { return true }
        return false
    }

    func withFlag(_ flag: String, enabled: Bool) -> RaidEntity {
        var copy = self
        if enabled {
            if copy.flags.contains(flag) == false {
                copy.flags.append(flag)
            }
        } else {
            copy.flags.removeAll { $0 == flag }
        }
        return copy
    }
}

struct RaidMapInfo: Equatable {
    var length: Double
    var width: Double
    var heightCap: Double
    var mapId: String?
}

struct RaidWorld: Equatable {
    var raidId: String
    var roomId: Int
    var selfId: String
    var initiatorId: String
    var map: RaidMapInfo
    var startX: Double
    var startZ: Double
    /// Fixed heading from `START` toward the boss's spawn. Stays put if the boss chases.
    var roomNorthHeading: Double
    var tickHz: Double
    var tick: Int
    var entities: [RaidEntity]
    var targetedId: String?
    var aoeVisual: RaidAoEVisual?
    /// Attacker id → wall-clock time when the light-red nameplate flash ends.
    var attackFlashUntil: [String: TimeInterval] = [:]
    /// Monotonic count of melee swings per entity, so renderers see every swing even when anim_state stays attack.
    var meleeSerial: [String: Int] = [:]
    /// Monotonic count of spell casts per entity.
    var castSerial: [String: Int] = [:]
    /// Authoritative player movement speed (ft/s), for both walking and strafing.
    var walkSpeed: Double = RaidMath.walkSpeed
    /// Authoritative mob movement speed (ft/s), used for the mob animation fallback.
    var mobWalkSpeed: Double = RaidMath.mobWalkSpeed

    var predictionTolerance: Double { RaidMath.predictionTolerance(speed: walkSpeed, tickHz: tickHz) }

    /// Nameplate flash duration after another character hits the local player.
    static let attackFlashDuration: TimeInterval = 0.25

    var selfPlayer: RaidEntity? {
        entities.first { $0.id == selfId }
    }

    func isAttackFlashing(_ id: String, now: TimeInterval) -> Bool {
        (attackFlashUntil[id] ?? 0) > now
    }

    mutating func flashAttacker(_ id: String, now: TimeInterval) {
        guard id != selfId else { return }
        attackFlashUntil[id] = now + Self.attackFlashDuration
    }

    mutating func noteMelee(_ id: String) {
        meleeSerial[id, default: 0] += 1
    }

    mutating func noteCast(_ id: String) {
        castSerial[id, default: 0] += 1
    }

    mutating func expireAttackFlashes(now: TimeInterval) {
        let next = attackFlashUntil.filter { $0.value > now }
        if next != attackFlashUntil {
            attackFlashUntil = next
        }
    }

    var bossAlive: Bool {
        entities.contains { $0.kind == .mob && $0.isBoss && $0.isDead == false }
    }

    var boss: RaidEntity? {
        entities.first { $0.kind == .mob && $0.isBoss }
    }

    /// Heading from `START` toward a boss spawn. `0` (`+X`) when no boss is present.
    static func northHeading(startX: Double, startZ: Double, entities: [RaidEntity]) -> Double {
        let boss = entities.first { $0.kind == .mob && $0.isBoss }
        return RaidMath.roomNorthHeading(
            startX: startX,
            startZ: startZ,
            bossX: boss?.x,
            bossZ: boss?.z
        )
    }

    func entity(id: String) -> RaidEntity? {
        entities.first { $0.id == id }
    }

    mutating func replace(_ entity: RaidEntity) {
        if let index = entities.firstIndex(where: { $0.id == entity.id }) {
            entities[index] = entity
        } else {
            entities.append(entity)
        }
    }

    mutating func remove(id: String) {
        entities.removeAll { $0.id == id }
        if targetedId == id {
            targetedId = nil
        }
    }

    var losBlockers: [(x: Double, z: Double, halfExtent: Double)] {
        entities.compactMap { entity in
            guard entity.isSolidBox else { return nil }
            return (entity.x, entity.z, entity.radius)
        }
    }

    static func room1202Sandbox(playerName: String) -> RaidWorld {
        RaidWorld.spawn(
            blueprint: .room1202,
            raidId: "sandbox-1202",
            roomId: 1202,
            playerId: "player-1",
            playerName: playerName,
            initiator: true
        )
    }

    static func spawn(
        blueprint: RaidBlueprint,
        raidId: String,
        roomId: Int,
        playerId: String,
        playerName: String,
        initiator: Bool
    ) -> RaidWorld {
        let label = firstWord(playerName)
        let playerSpawn = RaidMath.clampSpawn(
            x: blueprint.startX,
            z: blueprint.startZ,
            radius: RaidMath.playerRadius,
            length: blueprint.length,
            width: blueprint.width
        )
        var flags = [String]()
        if initiator { flags.append(RaidFlag.initiator) }
        var entities: [RaidEntity] = [
            RaidEntity(
                id: playerId,
                kind: .player,
                label: label,
                keyword: label,
                x: playerSpawn.x,
                y: 0,
                z: playerSpawn.z,
                facing: 0,
                radius: RaidMath.playerRadius,
                height: RaidMath.playerHeight,
                modelId: "player_human",
                animState: .idle,
                flags: flags,
                hp: 100,
                maxHp: 100,
                mana: 50,
                maxMana: 50,
                mv: 80,
                maxMv: 80,
                vnum: nil
            )
        ]

        for item in blueprint.items {
            let info = RaidCatalog.item(item.vnum)
            let spawn = RaidMath.clampSpawn(
                x: item.x,
                z: item.z,
                radius: RaidMath.itemHalfExtent,
                length: blueprint.length,
                width: blueprint.width
            )
            var itemFlags: [String] = []
            if info.gettable { itemFlags.append(RaidFlag.gettable) }
            if info.interactive { itemFlags.append(RaidFlag.interactive) }
            entities.append(
                RaidEntity(
                    id: "item-\(item.vnum)",
                    kind: .item,
                    label: info.label,
                    keyword: info.keyword,
                    x: spawn.x,
                    y: 0,
                    z: spawn.z,
                    facing: 0,
                    radius: RaidMath.itemHalfExtent,
                    height: info.height,
                    modelId: info.modelId,
                    animState: .idle,
                    flags: itemFlags,
                    vnum: item.vnum
                )
            )
        }

        for npc in blueprint.npcs {
            entities.append(mobEntity(npc, boss: false, length: blueprint.length, width: blueprint.width))
        }
        entities.append(mobEntity(blueprint.boss, boss: true, length: blueprint.length, width: blueprint.width))

        return RaidWorld(
            raidId: raidId,
            roomId: roomId,
            selfId: playerId,
            initiatorId: initiator ? playerId : "",
            map: RaidMapInfo(
                length: blueprint.length,
                width: blueprint.width,
                heightCap: RaidMath.heightCap,
                mapId: blueprint.mapId
            ),
            startX: blueprint.startX,
            startZ: blueprint.startZ,
            roomNorthHeading: northHeading(
                startX: blueprint.startX,
                startZ: blueprint.startZ,
                entities: entities
            ),
            tickHz: RaidMath.defaultTickHz,
            tick: 0,
            entities: entities,
            targetedId: nil,
            aoeVisual: nil,
            attackFlashUntil: [:]
        )
    }

    private static func mobEntity(
        _ spawn: RaidBlueprintMob,
        boss: Bool,
        length: Double,
        width: Double
    ) -> RaidEntity {
        let info = RaidCatalog.mob(spawn.vnum, boss: boss)
        let point = RaidMath.clampSpawn(
            x: spawn.x,
            z: spawn.z,
            radius: info.radius,
            length: length,
            width: width
        )
        var flags: [String] = []
        if info.boss { flags.append(RaidFlag.boss) }
        return RaidEntity(
            id: "mob-\(spawn.vnum)",
            kind: .mob,
            label: info.label,
            keyword: info.keyword,
            x: point.x,
            y: 0,
            z: point.z,
            facing: Double.pi,
            radius: info.radius,
            height: info.height,
            modelId: info.modelId,
            animState: .idle,
            flags: flags,
            hp: info.hp,
            maxHp: info.hp,
            vnum: spawn.vnum
        )
    }

    static func firstWord(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "player" }
        return String(trimmed.split(whereSeparator: \.isWhitespace).first ?? "player")
    }

    static func lastWord(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        let last = String(trimmed.split(whereSeparator: \.isWhitespace).last ?? "")
        let cleaned = last.trimmingCharacters(in: .punctuationCharacters)
        return cleaned.isEmpty ? last : cleaned
    }
}

struct RaidAoEVisual: Equatable {
    var sourceId: String
    var x: Double
    var z: Double
    var radius: Double
    var remaining: Double
}
