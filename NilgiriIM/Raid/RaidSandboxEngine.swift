import Foundation

/// Offline Room 1202 simulation so the 3D viewport can be tested with no Raid Service.
final class RaidSandboxEngine {
    private(set) var world: RaidWorld
    private(set) var log: [String] = []
    private var moveX = 0.0
    private var moveZ = 0.0
    private var pendingFacing: Double?
    private var lastMeleeAt: [String: TimeInterval] = [:]
    private var nextActionAt: [String: TimeInterval] = [:]
    private var waitNoticeUntil: [String: TimeInterval] = [:]
    private var stunUntil: [String: TimeInterval] = [:]
    /// Last injected clock. `tick` / action methods keep this monotonic for tests.
    private var clockNow: TimeInterval = 0
    private var ended = false

    var onLeave: (() -> Void)?

    init(playerName: String) {
        world = .room1202Sandbox(playerName: playerName)
        append("Room 1202 sandbox. Walk with the D-pad. Tap a mob to target.")
        append("Coin is gettable. Fountain drinks within 3 ft. Leave by touching the raid entrance.")
    }

    var isEnded: Bool { ended }

    func setMove(dx: Double, dz: Double) {
        let normalized = RaidMath.normalizeMove(dx: dx, dz: dz)
        moveX = normalized.dx
        moveZ = normalized.dz
    }

    /// Independent look direction. Backpedaling keeps this facing instead of flipping it.
    func setFacing(_ facing: Double) {
        pendingFacing = RaidMath.wrapAngle(facing)
    }

    func setTarget(_ entityId: String) {
        if entityId.isEmpty {
            world.targetedId = nil
            append("Target cleared.")
            return
        }
        guard let entity = world.entity(id: entityId) else {
            append("No such target.")
            return
        }
        world.targetedId = entityId
        append("Target: \(entity.label).")
    }

    func tap(entityId: String, now: TimeInterval? = nil) {
        let now = resolvedNow(now)
        guard let entity = world.entity(id: entityId) else { return }
        switch entity.kind {
        case .mob:
            setTarget(entityId)
        case .corpse:
            perform(kind: "loot", targetId: entityId, spell: nil, aoe: nil, verb: nil, text: nil, now: now)
        case .item:
            if entity.isGettable {
                perform(kind: "pickup", targetId: entityId, spell: nil, aoe: nil, verb: nil, text: nil, now: now)
            } else if entity.isInteractive {
                perform(kind: "use", targetId: entityId, spell: nil, aoe: nil, verb: "drink", text: nil, now: now)
            } else {
                append("\(entity.label) is an obstacle.")
            }
        case .player, .obstacle:
            setTarget(entityId)
        }
    }

    func hotButton(_ name: String, now: TimeInterval? = nil) {
        let now = resolvedNow(now)
        switch name.lowercased() {
        case "attack":
            perform(kind: "attack", targetId: world.targetedId, spell: nil, aoe: nil, verb: nil, text: nil, now: now)
        case "kick":
            perform(kind: "cast", targetId: world.targetedId, spell: "kick", aoe: false, verb: nil, text: nil, now: now)
        case "heal":
            perform(kind: "cast", targetId: supportTargetId(), spell: "heal", aoe: false, verb: nil, text: nil, now: now)
        case "bless":
            perform(kind: "cast", targetId: supportTargetId(), spell: "bless", aoe: false, verb: nil, text: nil, now: now)
        case "fireball":
            perform(kind: "cast", targetId: world.targetedId, spell: "fireball", aoe: true, verb: nil, text: nil, now: now)
        case "loot", "use", "loot/use":
            performContextUse(now: now)
        case "leave":
            perform(kind: "leave", targetId: nil, spell: nil, aoe: nil, verb: nil, text: nil, now: now)
        default:
            append("Unknown action \(name).")
        }
    }

    func command(_ raw: String, now: TimeInterval? = nil) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty == false else { return }
        perform(kind: "command", targetId: nil, spell: nil, aoe: nil, verb: nil, text: text, now: resolvedNow(now))
    }

    func tick(dt: Double, now: TimeInterval) {
        clockNow = now
        guard ended == false else { return }
        world.tick += 1
        world.expireAttackFlashes(now: now)
        expireStun(now: now)
        moveSelf(dt: dt)
        moveMobs(dt: dt)
        resolveMobMelee(now: now)
        if var visual = world.aoeVisual {
            visual.remaining -= dt
            world.aoeVisual = visual.remaining > 0 ? visual : nil
        }
        if var player = world.selfPlayer, player.animState == .attack || player.animState == .cast {
            player.animState = hypot(moveX, moveZ) > 0.05 ? .walk : .idle
            world.replace(player)
        }
    }

    // MARK: - Actions

    private func perform(
        kind: String,
        targetId: String?,
        spell: String?,
        aoe: Bool?,
        verb: String?,
        text: String?,
        now: TimeInterval
    ) {
        clockNow = now
        guard ended == false else { return }
        guard var player = world.selfPlayer else { return }
        if player.isDead, kind != "leave" {
            append("You are dead. Leave the raid.")
            return
        }
        if player.isPetrified {
            append("You are petrified.")
            return
        }
        if player.isStunned, kind != "leave" {
            append("You are stunned.")
            return
        }

        switch kind {
        case "attack":
            melee(player: &player, targetId: targetId, damage: 12, stun: false, label: "hit", now: now)
        case "cast":
            cast(player: &player, targetId: targetId, spell: spell ?? "", aoe: aoe ?? false, now: now)
        case "loot":
            loot(player: player, targetId: targetId, now: now)
        case "pickup":
            pickup(player: player, targetId: targetId, now: now)
        case "use":
            use(player: &player, targetId: targetId, verb: verb ?? "drink", now: now)
        case "leave":
            leave(player: player)
        case "command":
            runCommand(text ?? "", player: player, now: now)
            return
        default:
            append("Unknown action.")
        }
        if world.entity(id: player.id) != nil {
            world.replace(player)
        }
    }

    private func performContextUse(now: TimeInterval) {
        guard let player = world.selfPlayer else { return }
        if let corpse = nearest(kind: .corpse, to: player), inReach(player, corpse) {
            perform(kind: "loot", targetId: corpse.id, spell: nil, aoe: nil, verb: nil, text: nil, now: now)
            return
        }
        if let item = nearestInteractable(to: player) {
            if item.isGettable {
                perform(kind: "pickup", targetId: item.id, spell: nil, aoe: nil, verb: nil, text: nil, now: now)
            } else {
                perform(kind: "use", targetId: item.id, spell: nil, aoe: nil, verb: "drink", text: nil, now: now)
            }
            return
        }
        if nearestInReach(to: player) != nil {
            append("You must face it.")
            return
        }
        append("Nothing to loot or use within 3 ft.")
    }

    private func melee(
        player: inout RaidEntity,
        targetId: String?,
        damage: Double,
        stun: Bool,
        label: String,
        now: TimeInterval,
        countsAsMeleeSwing: Bool = true
    ) {
        if countsAsMeleeSwing, rejectIfMeleeCooling(playerId: player.id, now: now) {
            return
        }
        if rejectIfWaiting(playerId: player.id, now: now) {
            return
        }
        guard let targetId, var target = world.entity(id: targetId), target.kind == .mob, target.isDead == false else {
            append("You have no mob targeted.")
            return
        }
        guard RaidMath.circlesInMeleeReach(
            x1: player.x, z1: player.z, r1: player.radius,
            x2: target.x, z2: target.z, r2: target.radius
        ) else {
            append("\(target.label) is out of reach.")
            return
        }
        guard faces(player, target) else {
            append("You must face your target.")
            return
        }
        player.animState = .attack
        let hp = max(0, (target.hp ?? 0) - damage)
        target.hp = hp
        append("You \(label) \(target.label) for \(Int(damage)).")
        if stun {
            target = target.withFlag(RaidFlag.stunned, enabled: true)
            target.animState = .stun
            stunUntil[target.id] = now + RaidMath.kickStunDuration
            append("\(target.label) is stunned.")
        }
        if hp <= 0 {
            killMob(&target)
        } else {
            world.replace(target)
        }
        if countsAsMeleeSwing {
            lastMeleeAt[player.id] = now
        }
        beginCadence(
            playerId: player.id,
            now: now,
            lag: stun ? RaidMath.kickStunDuration : RaidMath.actionCadenceInterval
        )
    }

    private func cast(player: inout RaidEntity, targetId: String?, spell: String, aoe: Bool, now: TimeInterval) {
        if rejectIfWaiting(playerId: player.id, now: now) {
            return
        }
        let manaCost: Double
        switch spell {
        case "heal": manaCost = 10
        case "bless": manaCost = 8
        case "fireball": manaCost = 15
        case "kick": manaCost = 0
        default:
            append("You do not know \(spell).")
            return
        }
        if (player.mana ?? 0) < manaCost {
            append("You do not have enough mana.")
            return
        }

        if spell == "heal" {
            applySupport(player: &player, targetId: targetId, spell: "heal", manaCost: manaCost, now: now)
            return
        }
        if spell == "bless" {
            applySupport(player: &player, targetId: targetId, spell: "bless", manaCost: manaCost, now: now)
            return
        }
        if spell == "kick" {
            melee(player: &player, targetId: targetId, damage: 8, stun: true, label: "kick", now: now)
            return
        }

        guard let targetId, let target = world.entity(id: targetId), target.kind == .mob else {
            append("You have no mob targeted.")
            return
        }

        if aoe {
            guard RaidMath.inAoERange(x1: player.x, z1: player.z, x2: target.x, z2: target.z) else {
                append("\(target.label) is outside the 25 ft blast.")
                return
            }
            player.mana = (player.mana ?? 0) - manaCost
            player.animState = .cast
            world.aoeVisual = RaidAoEVisual(
                sourceId: player.id,
                x: player.x,
                z: player.z,
                radius: RaidMath.aoeRadius,
                remaining: 1.2
            )
            var hits: [String] = []
            var blocked: [String] = []
            for mob in world.entities where mob.kind == .mob && mob.isDead == false {
                let inRange = RaidMath.inAoERange(x1: player.x, z1: player.z, x2: mob.x, z2: mob.z)
                guard inRange else { continue }
                let los = RaidMath.hasLineOfSight(
                    fromX: player.x, fromZ: player.z,
                    toX: mob.x, toZ: mob.z,
                    blockers: world.losBlockers
                )
                if los {
                    hits.append(mob.id)
                } else {
                    blocked.append(mob.id)
                }
            }
            append("You cast fireball.")
            for id in hits {
                guard var mob = world.entity(id: id) else { continue }
                let hp = max(0, (mob.hp ?? 0) - 25)
                mob.hp = hp
                append("Fireball hits \(mob.label) for 25.")
                if hp <= 0 {
                    killMob(&mob)
                } else {
                    world.replace(mob)
                }
            }
            for id in blocked {
                if let mob = world.entity(id: id) {
                    append("\(mob.label) is blocked from the blast.")
                }
            }
            beginCadence(playerId: player.id, now: now, lag: RaidMath.actionCadenceInterval)
            return
        }

        guard RaidMath.circlesInMeleeReach(
            x1: player.x, z1: player.z, r1: player.radius,
            x2: target.x, z2: target.z, r2: target.radius
        ) else {
            append("\(target.label) is out of reach.")
            return
        }
        guard faces(player, target) else {
            append("You must face your target.")
            return
        }
        let los = RaidMath.hasLineOfSight(
            fromX: player.x, fromZ: player.z,
            toX: target.x, toZ: target.z,
            blockers: world.losBlockers
        )
        guard los else {
            append("Line of sight to \(target.label) is blocked.")
            return
        }
        player.mana = (player.mana ?? 0) - manaCost
        melee(
            player: &player,
            targetId: targetId,
            damage: 18,
            stun: false,
            label: "blast",
            now: now,
            countsAsMeleeSwing: false
        )
    }

    private func applySupport(
        player: inout RaidEntity,
        targetId: String?,
        spell: String,
        manaCost: Double,
        now: TimeInterval
    ) {
        let resolvedId = targetId ?? player.id
        if resolvedId == player.id {
            player.mana = (player.mana ?? 0) - manaCost
            player.animState = .cast
            if spell == "heal" {
                player.hp = min(player.maxHp ?? 100, (player.hp ?? 0) + 25)
                append("You heal yourself.")
            } else {
                append("You bless yourself.")
            }
            beginCadence(playerId: player.id, now: now, lag: RaidMath.actionCadenceInterval)
            return
        }
        guard let target = world.entity(id: resolvedId), target.kind == .player, target.isDead == false else {
            append("You have no one to \(spell).")
            return
        }
        guard RaidMath.inAoERange(
            x1: player.x, z1: player.z,
            x2: target.x, z2: target.z,
            radius: RaidMath.supportRange
        ) else {
            append("\(target.label) is out of range.")
            return
        }
        guard faces(player, target) else {
            append("You must face your target.")
            return
        }
        let los = RaidMath.hasLineOfSight(
            fromX: player.x, fromZ: player.z,
            toX: target.x, toZ: target.z,
            blockers: world.losBlockers
        )
        guard los else {
            append("Line of sight to \(target.label) is blocked.")
            return
        }
        player.mana = (player.mana ?? 0) - manaCost
        player.animState = .cast
        if spell == "heal" {
            var healed = target
            healed.hp = min(healed.maxHp ?? 100, (healed.hp ?? 0) + 25)
            world.replace(healed)
            append("You heal \(target.label).")
        } else {
            append("You bless \(target.label).")
        }
        beginCadence(playerId: player.id, now: now, lag: RaidMath.actionCadenceInterval)
    }

    private func loot(player: RaidEntity, targetId: String?, now: TimeInterval) {
        if rejectIfWaiting(playerId: player.id, now: now) {
            return
        }
        guard player.isInitiator || player.id == world.initiatorId else {
            append("Only the raid initiator can loot.")
            return
        }
        guard let targetId, let corpse = world.entity(id: targetId), corpse.kind == .corpse else {
            append("There is no corpse to loot.")
            return
        }
        guard inReach(player, corpse) else {
            append("The corpse is out of reach.")
            return
        }
        guard faces(player, corpse) else {
            append("You must face it.")
            return
        }
        if corpse.isLooted {
            append("The corpse is already looted.")
            return
        }
        world.replace(corpse.withFlag(RaidFlag.looted, enabled: true))
        append("You loot the corpse of \(corpse.label).")
        beginCadence(playerId: player.id, now: now, lag: RaidMath.actionCadenceInterval)
    }

    private func pickup(player: RaidEntity, targetId: String?, now: TimeInterval) {
        if rejectIfWaiting(playerId: player.id, now: now) {
            return
        }
        guard player.isInitiator || player.id == world.initiatorId else {
            append("Only the raid initiator can pick that up.")
            return
        }
        guard let targetId, let item = world.entity(id: targetId), item.kind == .item else {
            append("There is nothing to pick up.")
            return
        }
        guard item.isGettable else {
            append("You cannot pick up \(item.label).")
            return
        }
        guard inReach(player, item) else {
            append("\(item.label) is out of reach.")
            return
        }
        guard faces(player, item) else {
            append("You must face it.")
            return
        }
        world.remove(id: item.id)
        append("You pick up \(item.label).")
        beginCadence(playerId: player.id, now: now, lag: RaidMath.actionCadenceInterval)
    }

    private func use(player: inout RaidEntity, targetId: String?, verb: String, now: TimeInterval) {
        if rejectIfWaiting(playerId: player.id, now: now) {
            return
        }
        guard let targetId, let item = world.entity(id: targetId), item.kind == .item else {
            append("There is nothing to use.")
            return
        }
        guard item.isInteractive else {
            append("You cannot \(verb) \(item.label).")
            return
        }
        guard inReach(player, item) else {
            append("\(item.label) is out of reach.")
            return
        }
        guard faces(player, item) else {
            append("You must face it.")
            return
        }
        append("You \(verb) \(item.label).")
        if verb == "drink" {
            player.hp = min(player.maxHp ?? 100, (player.hp ?? 0) + 5)
        }
        beginCadence(playerId: player.id, now: now, lag: RaidMath.actionCadenceInterval)
    }

    private func leave(player: RaidEntity) {
        let atEntrance = RaidMath.isTouchingEntrance(
            playerX: player.x, playerZ: player.z, playerRadius: player.radius,
            startX: world.startX, startZ: world.startZ
        )
        if player.isDead || world.bossAlive == false || atEntrance {
            ended = true
            append("You leave the raid.")
            onLeave?()
            return
        }
        append("Move to the raid entrance to leave.")
    }

    private func runCommand(_ text: String, player: RaidEntity, now: TimeInterval) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let parts = lower.split(whereSeparator: \.isWhitespace).map(String.init)
        let verb = parts.first ?? ""
        let rest = parts.dropFirst().joined(separator: " ")

        if verb == "leave" {
            leave(player: player)
            return
        }
        if verb == "look" {
            lookAround(player: player, rest: rest)
            return
        }
        if verb == "inventory" {
            append("You are empty handed.")
            return
        }
        if verb == "drink" {
            if let fountain = world.entities.first(where: { $0.kind == .item && $0.matchesCommandName("fountain") }) {
                var mutable = player
                use(player: &mutable, targetId: fountain.id, verb: "drink", now: now)
                world.replace(mutable)
            } else {
                append("There is no fountain here.")
            }
            return
        }
        if verb == "loot" || verb == "get" || lower.contains("corpse") {
            if lower.contains("coin"), let coin = world.entities.first(where: { $0.kind == .item && $0.matchesCommandName("coin") }) {
                pickup(player: player, targetId: coin.id, now: now)
                return
            }
            if let corpse = nearest(kind: .corpse, to: player) {
                loot(player: player, targetId: corpse.id, now: now)
            } else {
                append("There is no corpse here.")
            }
            return
        }
        if verb == "hit" || verb == "kill" || verb == "attack" {
            attackNamedOrTargeted(rest, player: player, now: now)
            return
        }
        if verb == "kick" {
            if rest.isEmpty == false {
                attackNamedOrTargeted(rest, player: player, kick: true, now: now)
            } else {
                var mutable = player
                cast(player: &mutable, targetId: world.targetedId, spell: "kick", aoe: false, now: now)
                world.replace(mutable)
            }
            return
        }
        if verb == "heal" || verb == "bless" || verb == "fireball" {
            var mutable = player
            cast(
                player: &mutable,
                targetId: verb == "fireball" ? world.targetedId : supportTargetId(),
                spell: verb,
                aoe: verb == "fireball",
                now: now
            )
            world.replace(mutable)
            return
        }
        if verb == "cast" {
            var mutable = player
            let aoe = rest.contains("fireball")
            let name = rest.replacingOccurrences(of: "'", with: "").split(separator: " ").first.map(String.init) ?? rest
            let targetId = (name == "heal" || name == "bless") ? supportTargetId() : world.targetedId
            cast(player: &mutable, targetId: targetId, spell: name, aoe: aoe, now: now)
            world.replace(mutable)
            return
        }
        // smile, flee, eat, quaff, recite, and any other typed line still enter the raid.
        if rejectIfWaiting(playerId: player.id, now: now) {
            return
        }
        append(trimmed)
        beginCadence(playerId: player.id, now: now, lag: RaidMath.actionCadenceInterval)
    }

    private func attackNamedOrTargeted(_ name: String, player: RaidEntity, kick: Bool = false, now: TimeInterval) {
        let mob: RaidEntity?
        if name.isEmpty {
            if let id = world.targetedId {
                mob = world.entity(id: id)
            } else {
                mob = nil
            }
        } else {
            mob = world.entities.first {
                $0.kind == .mob && $0.isDead == false && $0.matchesCommandName(name)
            }
        }
        guard let mob, mob.kind == .mob else {
            if name.isEmpty {
                append("You have no mob targeted.")
            } else {
                append("You do not see \(name).")
            }
            return
        }
        world.targetedId = mob.id
        var mutable = player
        if kick {
            cast(player: &mutable, targetId: mob.id, spell: "kick", aoe: false, now: now)
        } else {
            melee(player: &mutable, targetId: mob.id, damage: 12, stun: false, label: "hit", now: now)
        }
        world.replace(mutable)
    }

    private func lookAround(player: RaidEntity, rest: String) {
        if rest.isEmpty == false {
            if let entity = world.entities.first(where: { $0.matchesCommandName(rest) }) {
                append("You look at \(entity.label).")
                return
            }
            append("You do not see \(rest).")
            return
        }
        if let id = world.targetedId, let entity = world.entity(id: id) {
            append("You look at \(entity.label).")
            return
        }
        let nearby = world.entities
            .filter { $0.id != player.id }
            .sorted {
                RaidMath.distance(x1: player.x, z1: player.z, x2: $0.x, z2: $0.z)
                    < RaidMath.distance(x1: player.x, z1: player.z, x2: $1.x, z2: $1.z)
            }
            .prefix(3)
            .map(\.label)
        if nearby.isEmpty {
            append("You see the raid hall.")
        } else {
            append("You see \(nearby.joined(separator: ", ")).")
        }
    }

    // MARK: - Cadence

    private func resolvedNow(_ now: TimeInterval?) -> TimeInterval {
        if let now {
            clockNow = now
            return now
        }
        return clockNow
    }

    /// True when this character is still inside the post-action wait.
    @discardableResult
    private func rejectIfWaiting(playerId: String, now: TimeInterval) -> Bool {
        let readyAt = nextActionAt[playerId] ?? 0
        guard now + 1e-9 < readyAt else { return false }
        noteWait(playerId: playerId, now: now, readyAt: readyAt)
        return true
    }

    /// True when this character already swung this fight round.
    @discardableResult
    private func rejectIfMeleeCooling(playerId: String, now: TimeInterval) -> Bool {
        guard let last = lastMeleeAt[playerId] else { return false }
        let readyAt = last + RaidMath.fightRoundInterval
        guard now + 1e-9 < readyAt else { return false }
        noteWait(playerId: playerId, now: now, readyAt: readyAt)
        return true
    }

    private func noteWait(playerId: String, now: TimeInterval, readyAt: TimeInterval) {
        if now + 1e-9 >= (waitNoticeUntil[playerId] ?? 0) {
            append("Wait a moment.")
            waitNoticeUntil[playerId] = readyAt
        }
    }

    private func beginCadence(playerId: String, now: TimeInterval, lag: TimeInterval) {
        nextActionAt[playerId] = now + lag
        waitNoticeUntil[playerId] = 0
    }

    // MARK: - Simulation

    private func moveSelf(dt: Double) {
        guard var player = world.selfPlayer else { return }
        if player.movementLocked {
            player.animState = player.isPetrified ? .stone : (player.isDead ? .death : .stun)
            world.replace(player)
            return
        }
        if let pendingFacing {
            player.facing = pendingFacing
        }
        let speed = RaidMath.walkSpeed * dt
        let stepX = moveX * speed
        let stepZ = moveZ * speed
        if hypot(stepX, stepZ) < 1e-6 {
            if player.animState == .walk { player.animState = .idle }
            world.replace(player)
            return
        }
        let next = resolveMovement(
            moverId: player.id,
            x: player.x, z: player.z,
            dx: stepX, dz: stepZ,
            radius: player.radius
        )
        player.x = next.x
        player.z = next.z
        player.animState = .walk
        if var mv = player.mv {
            mv = max(0, mv - dt)
            player.mv = mv
        }
        world.replace(player)
    }

    private func moveMobs(dt: Double) {
        guard let player = world.selfPlayer, player.isDead == false else { return }
        for mob in world.entities where mob.kind == .mob && mob.isDead == false {
            var nextMob = mob
            if nextMob.isStunned {
                nextMob.animState = .stun
                world.replace(nextMob)
                continue
            }
            let dist = RaidMath.distance(x1: mob.x, z1: mob.z, x2: player.x, z2: player.z)
            let aggro = mob.isBoss ? 80.0 : 50.0
            if dist > aggro {
                nextMob.animState = .idle
                world.replace(nextMob)
                continue
            }
            let surface = dist - mob.radius - player.radius
            if surface <= RaidMath.meleeReach {
                nextMob.facing = RaidMath.facing(dx: player.x - mob.x, dz: player.z - mob.z)
                nextMob.animState = .idle
                world.replace(nextMob)
                continue
            }
            let step = RaidMath.mobWalkSpeed * dt
            let ux = (player.x - mob.x) / max(dist, 1e-6)
            let uz = (player.z - mob.z) / max(dist, 1e-6)
            let moved = resolveMovement(
                moverId: mob.id,
                x: mob.x, z: mob.z,
                dx: ux * step, dz: uz * step,
                radius: mob.radius
            )
            nextMob.x = moved.x
            nextMob.z = moved.z
            nextMob.facing = RaidMath.facing(dx: ux, dz: uz)
            nextMob.animState = .walk
            world.replace(nextMob)
        }
    }

    private func resolveMobMelee(now: TimeInterval) {
        guard var player = world.selfPlayer, player.isDead == false, player.isPetrified == false else { return }
        for mob in world.entities where mob.kind == .mob && mob.isDead == false && mob.isStunned == false {
            guard RaidMath.circlesInMeleeReach(
                x1: player.x, z1: player.z, r1: player.radius,
                x2: mob.x, z2: mob.z, r2: mob.radius
            ) else { continue }
            guard RaidMath.isFacing(
                fromX: mob.x, fromZ: mob.z, facing: mob.facing,
                targetX: player.x, targetZ: player.z
            ) else { continue }
            if let last = lastMeleeAt[mob.id], now - last < RaidMath.fightRoundInterval { continue }
            lastMeleeAt[mob.id] = now
            world.flashAttacker(mob.id, now: now)
            var attacking = mob
            attacking.animState = .attack
            world.replace(attacking)
            let damage = mob.isBoss ? 18.0 : 6.0
            let hp = max(0, (player.hp ?? 0) - damage)
            player.hp = hp
            append("\(mob.label) hits you for \(Int(damage)).")
            if hp <= 0 {
                player = player.withFlag(RaidFlag.dead, enabled: true)
                player.animState = .death
                player.hp = 0
                append("You die.")
            }
        }
        world.replace(player)
    }

    private func expireStun(now: TimeInterval) {
        for (id, until) in stunUntil where now >= until {
            stunUntil[id] = nil
            guard var entity = world.entity(id: id) else { continue }
            entity = entity.withFlag(RaidFlag.stunned, enabled: false)
            if entity.animState == .stun { entity.animState = .idle }
            world.replace(entity)
        }
        if var player = world.selfPlayer, player.isStunned, let until = stunUntil[player.id], now >= until {
            player = player.withFlag(RaidFlag.stunned, enabled: false)
            world.replace(player)
        }
    }

    /// Solid items/fixtures plus live players and mobs. Corpses and dead bodies stay walkable.
    private func resolveMovement(
        moverId: String,
        x: Double,
        z: Double,
        dx: Double,
        dz: Double,
        radius: Double
    ) -> (x: Double, z: Double) {
        var boxes: [(x: Double, z: Double, halfExtent: Double)] = []
        var circles: [(x: Double, z: Double, radius: Double)] = []
        for entity in world.entities where entity.id != moverId {
            if entity.isSolidBox {
                boxes.append((entity.x, entity.z, entity.radius))
            } else if entity.isSolidCharacter {
                circles.append((entity.x, entity.z, entity.radius))
            }
        }
        return RaidMath.resolveMovement(
            x: x, z: z, dx: dx, dz: dz, radius: radius,
            boxes: boxes, circles: circles,
            length: world.map.length, width: world.map.width
        )
    }

    private func killMob(_ mob: inout RaidEntity) {
        append("\(mob.label) is dead.")
        let corpse = RaidEntity(
            id: "corpse-\(mob.vnum ?? 0)",
            kind: .corpse,
            label: "corpse",
            keyword: mob.keyword,
            x: mob.x,
            y: 0,
            z: mob.z,
            facing: mob.facing,
            radius: mob.radius,
            height: mob.height,
            modelId: mob.modelId,
            animState: .death,
            flags: [],
            vnum: mob.vnum
        )
        world.remove(id: mob.id)
        world.replace(corpse)
        if mob.isBoss {
            append("The boss is down. You may leave.")
        }
    }

    private func supportTargetId() -> String {
        if let id = world.targetedId,
           let entity = world.entity(id: id),
           entity.kind == .player {
            return id
        }
        return world.selfId
    }

    private func faces(_ player: RaidEntity, _ entity: RaidEntity) -> Bool {
        RaidMath.isFacing(
            fromX: player.x, fromZ: player.z, facing: player.facing,
            targetX: entity.x, targetZ: entity.z
        )
    }

    private func inReach(_ player: RaidEntity, _ entity: RaidEntity) -> Bool {
        if entity.isSolidBox {
            return RaidMath.circleInMeleeReachOfBox(
                px: player.x, pz: player.z, playerRadius: player.radius,
                boxX: entity.x, boxZ: entity.z, halfExtent: entity.radius
            )
        }
        return RaidMath.circlesInMeleeReach(
            x1: player.x, z1: player.z, r1: player.radius,
            x2: entity.x, z2: entity.z, r2: entity.radius
        )
    }

    private func nearest(kind: RaidEntityKind, to player: RaidEntity) -> RaidEntity? {
        world.entities
            .filter { $0.kind == kind }
            .min { lhs, rhs in
                RaidMath.distance(x1: player.x, z1: player.z, x2: lhs.x, z2: lhs.z)
                    < RaidMath.distance(x1: player.x, z1: player.z, x2: rhs.x, z2: rhs.z)
            }
    }

    private func nearestInteractable(to player: RaidEntity) -> RaidEntity? {
        world.entities
            .filter {
                $0.kind == .item && ($0.isGettable || $0.isInteractive)
                    && inReach(player, $0) && faces(player, $0)
            }
            .min { lhs, rhs in
                RaidMath.distance(x1: player.x, z1: player.z, x2: lhs.x, z2: lhs.z)
                    < RaidMath.distance(x1: player.x, z1: player.z, x2: rhs.x, z2: rhs.z)
            }
    }

    private func nearestInReach(to player: RaidEntity) -> RaidEntity? {
        world.entities
            .filter { entity in
                if entity.kind == .corpse { return inReach(player, entity) }
                return entity.kind == .item && (entity.isGettable || entity.isInteractive) && inReach(player, entity)
            }
            .min { lhs, rhs in
                RaidMath.distance(x1: player.x, z1: player.z, x2: lhs.x, z2: lhs.z)
                    < RaidMath.distance(x1: player.x, z1: player.z, x2: rhs.x, z2: rhs.z)
            }
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 40 {
            log.removeFirst(log.count - 40)
        }
    }
}
