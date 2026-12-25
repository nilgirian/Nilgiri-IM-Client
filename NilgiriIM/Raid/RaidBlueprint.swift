import Foundation

enum RaidBlueprintError: Error, Equatable, LocalizedError {
    case invalid(line: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalid(let line, let message):
            return "line \(line): \(message)"
        }
    }
}

struct RaidBlueprintItem: Equatable {
    var vnum: Int
    var x: Double
    var z: Double
}

struct RaidBlueprintMob: Equatable {
    var vnum: Int
    var x: Double
    var z: Double
}

/// Parsed `RAID` room description. `MAP`, `START`, and exactly one `BOSS` are required.
struct RaidBlueprint: Equatable {
    var length: Double
    var width: Double
    var mapId: String?
    var startX: Double
    var startZ: Double
    var items: [RaidBlueprintItem]
    var boss: RaidBlueprintMob
    var npcs: [RaidBlueprintMob]

    static let room1202Text = """
    MAP 1000x500
    START 0,250
    # Gold coin 1/4 from the left, 1/4 up from the bottom
    ITEM VID#21 250,125
    # Fountain 3/4 from the left, 3/4 up from the bottom
    ITEM VID#3033 750,375
    # Queen Spider (boss) at middle of far right side
    BOSS VID#16004 1000,250
    # Beastly Fido at dead center
    NPC VID#3062 500,250
    """

    static var room1202: RaidBlueprint {
        // The checked-in Room 1202 text is the Phase 1 fixture.
        try! parse(room1202Text)
    }

    static func parse(_ text: String) throws -> RaidBlueprint {
        var length: Double?
        var width: Double?
        var mapId: String?
        var startX: Double?
        var startZ: Double?
        var items: [RaidBlueprintItem] = []
        var boss: RaidBlueprintMob?
        var npcs: [RaidBlueprintMob] = []
        var sawMap = false
        var sawStart = false

        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, raw) in lines.enumerated() {
            let lineNumber = index + 1
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard let directive = parts.first else { continue }

            switch directive {
            case "MAP":
                if sawMap {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "duplicate MAP")
                }
                guard parts.count == 2 || parts.count == 3 else {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "expected MAP <length>x<width> [<map_id>]")
                }
                let dims = parts[1].split(separator: "x", omittingEmptySubsequences: false)
                guard dims.count == 2,
                      let parsedLength = Double(dims[0]),
                      let parsedWidth = Double(dims[1]),
                      parsedLength > 0,
                      parsedWidth > 0 else {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "expected MAP <length>x<width> [<map_id>]")
                }
                if parts.count == 3 {
                    let id = parts[2]
                    guard isMapId(id) else {
                        throw RaidBlueprintError.invalid(line: lineNumber, message: "map_id must match [A-Za-z][A-Za-z0-9_]*")
                    }
                    mapId = id
                }
                length = parsedLength
                width = parsedWidth
                sawMap = true

            case "START":
                if sawStart {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "duplicate START")
                }
                guard parts.count == 2, let point = parsePoint(parts[1]) else {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "expected START <x>,<z>")
                }
                startX = point.x
                startZ = point.z
                sawStart = true

            case "ITEM":
                guard parts.count == 3, let vnum = parseVnum(parts[1]), let point = parsePoint(parts[2]) else {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "expected ITEM VID#<vnum> <x>,<z>")
                }
                items.append(RaidBlueprintItem(vnum: vnum, x: point.x, z: point.z))

            case "BOSS":
                if boss != nil {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "duplicate BOSS")
                }
                guard parts.count == 3, let vnum = parseVnum(parts[1]), let point = parsePoint(parts[2]) else {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "expected BOSS VID#<vnum> <x>,<z>")
                }
                boss = RaidBlueprintMob(vnum: vnum, x: point.x, z: point.z)

            case "NPC":
                guard parts.count == 3, let vnum = parseVnum(parts[1]), let point = parsePoint(parts[2]) else {
                    throw RaidBlueprintError.invalid(line: lineNumber, message: "expected NPC VID#<vnum> <x>,<z>")
                }
                npcs.append(RaidBlueprintMob(vnum: vnum, x: point.x, z: point.z))

            default:
                throw RaidBlueprintError.invalid(line: lineNumber, message: "unknown directive \(directive)")
            }
        }

        guard let length, let width else {
            throw RaidBlueprintError.invalid(line: 0, message: "MAP is required")
        }
        guard let startX, let startZ else {
            throw RaidBlueprintError.invalid(line: 0, message: "START is required")
        }
        guard let boss else {
            throw RaidBlueprintError.invalid(line: 0, message: "BOSS is required")
        }
        return RaidBlueprint(
            length: length,
            width: width,
            mapId: mapId,
            startX: startX,
            startZ: startZ,
            items: items,
            boss: boss,
            npcs: npcs
        )
    }

    private static func parseVnum(_ token: String) -> Int? {
        guard token.hasPrefix("VID#") else { return nil }
        return Int(token.dropFirst(4))
    }

    private static func parsePoint(_ token: String) -> (x: Double, z: Double)? {
        let parts = token.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let x = Double(parts[0]), let z = Double(parts[1]) else { return nil }
        return (x, z)
    }

    private static func isMapId(_ value: String) -> Bool {
        guard let first = value.first, first.isLetter else { return false }
        return value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
    }
}

/// Phase 1 labels, radii, and flags for Room 1202 VIDs. Unknown VIDs keep generic defaults.
enum RaidCatalog {
    struct ItemInfo {
        var label: String
        var keyword: String
        var gettable: Bool
        var interactive: Bool
        var height: Double
        var modelId: String
    }

    struct MobInfo {
        var label: String
        var keyword: String
        var radius: Double
        var height: Double
        var hp: Double
        var modelId: String
        var boss: Bool
    }

    static func item(_ vnum: Int) -> ItemInfo {
        switch vnum {
        case 21:
            return ItemInfo(
                label: "a gold coin",
                keyword: "coin",
                gettable: true,
                interactive: false,
                height: RaidMath.coinHeight,
                modelId: "item_coin"
            )
        case 3033:
            return ItemInfo(
                label: "a marble fountain",
                keyword: "fountain",
                gettable: false,
                interactive: true,
                height: RaidMath.fountainHeight,
                modelId: "item_fountain"
            )
        default:
            return ItemInfo(
                label: "item",
                keyword: "item",
                gettable: false,
                interactive: false,
                height: 1,
                modelId: "item_generic"
            )
        }
    }

    static func mob(_ vnum: Int, boss: Bool) -> MobInfo {
        switch vnum {
        case 3062:
            return MobInfo(
                label: "the beastly fido",
                keyword: "fido",
                radius: 3,
                height: 5,
                hp: 40,
                modelId: "npc_fido",
                boss: false
            )
        case 16004:
            return MobInfo(
                label: "the giant spider",
                keyword: "spider",
                radius: 6,
                height: 10,
                hp: 500,
                modelId: "boss_spider",
                boss: true
            )
        default:
            if boss {
                return MobInfo(
                    label: "boss",
                    keyword: "boss",
                    radius: RaidMath.bossMinRadius,
                    height: RaidMath.bossDefaultHeight,
                    hp: 200,
                    modelId: "boss_generic",
                    boss: true
                )
            }
            return MobInfo(
                label: "mob",
                keyword: "mob",
                radius: RaidMath.npcDefaultRadius,
                height: RaidMath.npcDefaultHeight,
                hp: 40,
                modelId: "npc_generic",
                boss: false
            )
        }
    }
}
