import XCTest
@testable import NilgiriIM

final class RaidProtocolTests: XCTestCase {
    func testAuthRoundTrip() throws {
        let encoded = try RaidWire.encode(RaidAuthMessage(token: "jt_8f3c1a9e2b7d4c60"))
        let decoded = try RaidWire.decoder.decode(RaidAuthMessage.self, from: Data(encoded.utf8))
        XCTAssertEqual(decoded.type, "auth")
        XCTAssertEqual(decoded.token, "jt_8f3c1a9e2b7d4c60")
        XCTAssertTrue(encoded.contains("\"type\":\"auth\"") || encoded.contains("\"type\" : \"auth\"") || encoded.contains("\"type\":\"auth\""))
        XCTAssertTrue(encoded.contains("jt_8f3c1a9e2b7d4c60"))
    }

    func testMoveAndTargetAndPingEncodeSnakeCase() throws {
        let move = try RaidWire.encode(RaidMoveMessage(dx: 1, dz: 0, facing: 0))
        XCTAssertTrue(move.contains("\"dx\""))
        XCTAssertTrue(move.contains("\"dz\""))
        XCTAssertTrue(move.contains("\"type\":\"move\"") || move.contains("move"))

        let target = try RaidWire.encode(RaidTargetMessage(entityId: "mob-16004"))
        XCTAssertTrue(target.contains("entity_id"))
        XCTAssertTrue(target.contains("mob-16004"))

        let ping = try RaidWire.encode(RaidPingMessage(t: 1_735_030_000_123))
        XCTAssertTrue(ping.contains("ping"))
    }

    func testActionOmitsNilFields() throws {
        let encoded = try RaidWire.encode(
            RaidActionMessage(kind: "cast", targetId: "mob-3062", spell: "fireball", aoe: true, verb: nil, text: nil)
        )
        XCTAssertTrue(encoded.contains("\"kind\":\"cast\"") || encoded.contains("cast"))
        XCTAssertTrue(encoded.contains("target_id"))
        XCTAssertTrue(encoded.contains("fireball"))
        XCTAssertFalse(encoded.contains("\"verb\""))
        XCTAssertFalse(encoded.contains("\"text\""))
    }

    func testRaidInitDecodesProtocolSample() throws {
        let json = """
        {
          "type": "raid_init",
          "raid_id": "raid-1202-1",
          "room_id": 1202,
          "self_id": "player-1",
          "initiator_id": "player-1",
          "map": { "length": 1000, "width": 500, "height_cap": 50, "map_id": null },
          "start": { "x": 0, "z": 250 },
          "tick_hz": 25,
          "entities": [
            {
              "id": "player-1",
              "kind": "player",
              "label": "Nilgirian",
              "x": 2.0,
              "y": 0.0,
              "z": 250.0,
              "facing": 0.0,
              "radius": 2.0,
              "height": 6.0,
              "model_id": "player_human",
              "anim_state": "idle",
              "flags": ["initiator"]
            },
            {
              "id": "mob-16004",
              "kind": "mob",
              "label": "spider",
              "x": 994.0,
              "y": 0.0,
              "z": 250.0,
              "facing": 3.1416,
              "radius": 6.0,
              "height": 10.0,
              "model_id": "boss_spider",
              "anim_state": "idle",
              "flags": ["boss"],
              "hp": 500,
              "max_hp": 500,
              "vnum": 16004
            }
          ]
        }
        """
        guard case .raidInit(let message) = try RaidWire.decodeInbound(json) else {
            return XCTFail("expected raid_init")
        }
        XCTAssertEqual(message.raidId, "raid-1202-1")
        XCTAssertEqual(message.roomId, 1202)
        XCTAssertEqual(message.map.heightCap, 50)
        XCTAssertEqual(message.entities.count, 2)
        XCTAssertEqual(message.entities[1].label, "spider")
        XCTAssertEqual(message.entities[1].asEntity().radius, 6)
        XCTAssertNil(message.entities[1].keyword)
        XCTAssertEqual(message.entities[1].asEntity().targetKeyword, "spider")
    }

    func testEntityKeywordDecodesWhenPresent() throws {
        let json = """
        {
          "type": "state_tick",
          "raid_id": "raid-1202-1",
          "tick": 1,
          "t": 1,
          "entities": [
            {
              "id": "mob-3062",
              "kind": "mob",
              "label": "the beastly fido",
              "keyword": "fido",
              "x": 500.0,
              "z": 250.0,
              "radius": 3.0,
              "height": 5.0
            }
          ]
        }
        """
        guard case .stateTick(let message) = try RaidWire.decodeInbound(json) else {
            return XCTFail("expected state_tick")
        }
        XCTAssertEqual(message.entities[0].label, "the beastly fido")
        XCTAssertEqual(message.entities[0].keyword, "fido")
        XCTAssertEqual(message.entities[0].asEntity().targetKeyword, "fido")
    }

    func testItemKeywordDecodesWhenPresent() throws {
        let json = """
        {
          "type": "state_tick",
          "raid_id": "raid-1202-1",
          "tick": 1,
          "t": 1,
          "entities": [
            {
              "id": "item-21",
              "kind": "item",
              "label": "a gold coin",
              "keyword": "coin",
              "x": 250.0,
              "z": 125.0,
              "radius": 1.0,
              "height": 1.0
            }
          ]
        }
        """
        guard case .stateTick(let message) = try RaidWire.decodeInbound(json) else {
            return XCTFail("expected state_tick")
        }
        XCTAssertEqual(message.entities[0].label, "a gold coin")
        XCTAssertEqual(message.entities[0].keyword, "coin")
        XCTAssertEqual(message.entities[0].asEntity().targetKeyword, "coin")
    }

    func testStateTickEventTextEndAndPong() throws {
        let tick = """
        {"type":"state_tick","raid_id":"raid-1202-1","tick":42,"t":1735030000123,"entities":[]}
        """
        guard case .stateTick(let state) = try RaidWire.decodeInbound(tick) else {
            return XCTFail("expected state_tick")
        }
        XCTAssertEqual(state.tick, 42)

        let event = """
        {"type":"event","kind":"spell_aoe","source_id":"player-1","spell":"fireball","radius":25.0,"hit_ids":["mob-3062"],"blocked_ids":["mob-16004"]}
        """
        guard case .event(let spell) = try RaidWire.decodeInbound(event) else {
            return XCTFail("expected event")
        }
        XCTAssertEqual(spell.kind, "spell_aoe")
        XCTAssertEqual(spell.hitIds, ["mob-3062"])

        let text = """
        {"type":"text","lines":["You hit Beastly Fido.","Fido bites you."]}
        """
        guard case .text(let overlay) = try RaidWire.decodeInbound(text) else {
            return XCTFail("expected text")
        }
        XCTAssertEqual(overlay.lines.count, 2)

        let end = """
        {"type":"raid_end","reason":"wipe","raid_id":"raid-1202-1","return_room_id":1201}
        """
        guard case .raidEnd(let ended) = try RaidWire.decodeInbound(end) else {
            return XCTFail("expected raid_end")
        }
        XCTAssertEqual(ended.reason, "wipe")
        XCTAssertEqual(ended.returnRoomId, 1201)

        let pong = """
        {"type":"pong","t":1735030000123}
        """
        guard case .pong(let reply) = try RaidWire.decodeInbound(pong) else {
            return XCTFail("expected pong")
        }
        XCTAssertEqual(reply.t, 1_735_030_000_123)
    }

    func testWebsocketURL() {
        XCTAssertEqual(RaidWire.websocketURL(host: "10.0.0.8")?.absoluteString, "ws://10.0.0.8:4101")
        XCTAssertEqual(RaidWire.websocketURL(host: "ws://raid.local:4101")?.absoluteString, "ws://raid.local:4101")
    }

    func testParseHandoffLine() {
        let line = #"NILGIRI-RAID {"type":"raid_handoff","raid_id":"r-1","room_id":1202,"room":1202,"ws_url":"ws://127.0.0.1:4101","join_token":"tok-123"}"#
        let payload = RaidHandoffPayload.parse(line: line)
        XCTAssertEqual(payload?.raidId, "r-1")
        XCTAssertEqual(payload?.roomId, 1202)
        XCTAssertEqual(payload?.wsURL, "ws://127.0.0.1:4101")
        XCTAssertEqual(payload?.joinToken, "tok-123")
        XCTAssertNil(payload?.playerId)
    }

    func testParseHandoffIgnoresANSIAndCRLF() {
        let line = "\u{001B}[1;33mNILGIRI-RAID {\"type\":\"raid_handoff\",\"raid_id\":\"r-1\",\"room\":1202,\"ws_url\":\"ws://127.0.0.1:4101\",\"join_token\":\"tok-123\",\"player_id\":\"player-1\"}\u{001B}[0m\r\n"
        let payload = RaidHandoffPayload.parse(line: line)
        XCTAssertEqual(payload?.raidId, "r-1")
        XCTAssertEqual(payload?.roomId, 1202)
        XCTAssertEqual(payload?.playerId, "player-1")
        XCTAssertTrue(RaidHandoffPayload.isControlLine(line, kind: "raid"))
    }

    func testParseRejectsNonHandoffLines() {
        XCTAssertNil(RaidHandoffPayload.parse(line: "NILGIRI: the world is quiet."))
        XCTAssertNil(RaidHandoffPayload.parse(line: "The Temple Square"))
        XCTAssertNil(RaidHandoffPayload.parse(line: #"NILGIRI-RAID {"type":"raid_end","raid_id":"r-1"}"#))
        XCTAssertFalse(RaidHandoffPayload.isControlLine("NILGIRI: hello", kind: "wizmsg"))
        XCTAssertTrue(RaidHandoffPayload.isControlLine("room text", kind: "RAID"))
    }

    func testHandoffRewritesLocalhostToConnectedIMHost() {
        let payload = RaidHandoffPayload.parse(
            line: #"NILGIRI-RAID {"type":"raid_handoff","raid_id":"r-1","room_id":1202,"room":1202,"ws_url":"ws://127.0.0.1:4101","join_token":"tok-123"}"#
        )
        let rewritten = payload?.resolvedWebSocketURL(connectedIMHost: "nilgiri.net")
        XCTAssertEqual(rewritten?.host, "nilgiri.net")
        XCTAssertEqual(rewritten?.port, 4101)
        XCTAssertEqual(rewritten?.scheme, "ws")

        let lan = payload?.resolvedWebSocketURL(connectedIMHost: "192.168.1.20")
        XCTAssertEqual(lan?.host, "192.168.1.20")
        XCTAssertEqual(lan?.port, 4101)

        let localClient = payload?.resolvedWebSocketURL(connectedIMHost: "127.0.0.1")
        XCTAssertEqual(localClient?.host, "127.0.0.1")
        XCTAssertEqual(localClient?.port, 4101)
    }

    func testHandoffKeepsExplicitRemoteWebSocketURL() {
        let payload = RaidHandoffPayload.parse(
            line: #"NILGIRI-RAID {"type":"raid_handoff","raid_id":"r-1","room_id":1202,"ws_url":"ws://raid.example:4101/raid","join_token":"tok-123"}"#
        )
        let resolved = payload?.resolvedWebSocketURL(connectedIMHost: "nilgiri.net")
        XCTAssertEqual(resolved?.host, "raid.example")
        XCTAssertEqual(resolved?.port, 4101)
        XCTAssertEqual(resolved?.path, "/raid")
    }

    func testRaidEndedDecodesAsRaidEnd() throws {
        let ended = """
        {"type":"raid_ended","reason":"recalled","raid_id":"raid-1202-1","room":1201}
        """
        guard case .raidEnd(let message) = try RaidWire.decodeInbound(ended) else {
            return XCTFail("expected raid_ended")
        }
        XCTAssertEqual(message.reason, "recalled")
        XCTAssertEqual(message.raidId, "raid-1202-1")
        XCTAssertEqual(message.returnRoomId, 1201)
    }

    func testResumeRaidHandoffWindowAcceptsFreshReplayAndDropsStale() {
        let now: Int64 = 1_767_200_000_000
        XCTAssertTrue(IMSession.shouldAcceptRaidHandoff(live: true, lineAtMs: 0, nowMs: now))
        XCTAssertTrue(IMSession.shouldAcceptRaidHandoff(live: false, lineAtMs: now - 5_000, nowMs: now))
        XCTAssertTrue(IMSession.shouldAcceptRaidHandoff(live: false, lineAtMs: now - IMSession.raidHandoffLaunchWindowMs, nowMs: now))
        XCTAssertFalse(IMSession.shouldAcceptRaidHandoff(live: false, lineAtMs: now - IMSession.raidHandoffLaunchWindowMs - 1, nowMs: now))
        XCTAssertFalse(IMSession.shouldAcceptRaidHandoff(live: false, lineAtMs: 0, nowMs: now))
    }

    @MainActor
    func testRaidLaunchStoreAcceptsFreshResumeTokenAndIgnoresStaleDismiss() {
        let store = RaidLaunchStore()
        let first = RaidHandoffPayload(
            raidId: "raid-1", roomId: 1202,
            wsURL: "wss://nilgiri.net/raid", joinToken: "tok-1"
        )
        let resumed = RaidHandoffPayload(
            raidId: "raid-1", roomId: 1202,
            wsURL: "wss://nilgiri.net/raid", joinToken: "tok-2"
        )
        XCTAssertTrue(store.openLive(first, connectedIMHost: "nilgiri.net"))
        let firstID = store.presentationID
        // Duplicate of first token is ignored.
        XCTAssertFalse(store.openLive(first, connectedIMHost: "nilgiri.net"))
        // Fresh resume token for the same raid replaces the presentation.
        XCTAssertTrue(store.openLive(resumed, connectedIMHost: "nilgiri.net"))
        XCTAssertNotEqual(store.presentationID, firstID)
        // Stale dismiss from the first session does not close the resumed raid.
        store.close(ifPresentationID: firstID)
        XCTAssertTrue(store.presented)
        // Dismiss from the active resumed session closes it.
        store.close(ifPresentationID: store.presentationID)
        XCTAssertFalse(store.presented)
    }

    func testRoomDescriptionLabelPrefersExplicitKeywordAndStripsFallbackPunctuation() throws {
        let withKeyword = RaidEntity(
            id: "7002",
            kind: .mob,
            label: "A beastly fi\ndo is here,\nsniffing the\n streets.",
            keyword: "fido",
            x: 500, y: 0, z: 250, facing: 0, radius: 3, height: 5,
            modelId: "npc_fido", animState: .idle, flags: []
        )
        XCTAssertEqual(withKeyword.targetKeyword, "fido")

        let withoutKeyword = RaidEntity(
            id: "7003",
            kind: .mob,
            label: "A beastly fi\ndo is here,\nsniffing the\n streets.",
            keyword: nil,
            x: 500, y: 0, z: 250, facing: 0, radius: 3, height: 5,
            modelId: "npc_fido", animState: .idle, flags: []
        )
        XCTAssertEqual(withoutKeyword.targetKeyword, "streets")
    }

    @MainActor
    private func makeLogTestSession(_ store: RaidLogStore, raidId: String) -> RaidSession {
        let handoff = RaidHandoffPayload(
            raidId: raidId, roomId: 1202, wsURL: "ws://127.0.0.1:1/raid",
            joinToken: UUID().uuidString, playerId: nil
        )
        let session = RaidSession(playerName: "Nilgirian", handoff: handoff, logStore: store)
        // Keep these tests independent of network callbacks.
        session.stopLive()
        return session
    }

    @MainActor
    private func startLogTestRaid(_ session: RaidSession, raidId: String) throws {
        let json = """
        {"type":"raid_init","raid_id":"__RAID__","room_id":1202,"self_id":"player-1","initiator_id":"player-1",
         "map":{"length":1000,"width":500,"height_cap":50},"start":{"x":0,"z":250},"tick_hz":25,"entities":[]}
        """.replacingOccurrences(of: "__RAID__", with: raidId)
        session.receiveInboundForTesting(try RaidWire.decodeInbound(json))
    }

    @MainActor
    func testRaidLogBacklogSurvivesRecreatingSessionForSameRaid() throws {
        let store = RaidLogStore()
        let first = makeLogTestSession(store, raidId: "raid-a")
        XCTAssertEqual(first.logLines, [])
        XCTAssertNotNil(first.connectionStatus)
        first.receiveSocketStatus("Connecting to ws://127.0.0.1:1/raid…")
        first.receiveSocketStatus("Raid socket open. Authenticating…")
        XCTAssertEqual(first.logLines, [])
        try startLogTestRaid(first, raidId: "raid-a")
        first.receiveInboundForTesting(.text(RaidTextMessage(type: "text", lines: ["You hit Fido.", "Fido misses you."])))
        let backlog = ["Raid started.", "You hit Fido.", "Fido misses you."]
        XCTAssertEqual(first.logLines, backlog)
        XCTAssertNil(first.connectionStatus)
        first.shutdown()

        let resumed = makeLogTestSession(store, raidId: "raid-a")
        defer { resumed.shutdown() }
        XCTAssertEqual(resumed.logLines, backlog)
        XCTAssertEqual(resumed.connectionStatus, "Reconnecting…")
        resumed.receiveSocketStatus("Connecting to ws://127.0.0.1:1/raid…")
        resumed.receiveSocketStatus("Raid socket open. Authenticating…")
        XCTAssertEqual(resumed.logLines, backlog)

        // A late message from the replaced session must not overwrite the restored backlog.
        first.receiveInboundForTesting(.text(RaidTextMessage(type: "text", lines: ["Late old message."])))
        try startLogTestRaid(resumed, raidId: "raid-a")
        XCTAssertEqual(resumed.logLines, backlog)
        XCTAssertNil(resumed.connectionStatus)
        resumed.receiveSocketStatus("Raid socket open. Authenticating…")
        XCTAssertNil(resumed.connectionStatus)

        let again = makeLogTestSession(store, raidId: "raid-a")
        XCTAssertEqual(again.logLines, backlog)
        again.shutdown()

        let different = makeLogTestSession(store, raidId: "raid-b")
        XCTAssertEqual(different.logLines, [])
        try startLogTestRaid(different, raidId: "raid-b")
        different.receiveInboundForTesting(.text(RaidTextMessage(type: "text", lines: ["Another raid."])))
        different.receiveInboundForTesting(.raidEnd(RaidEndMessage(type: "raid_end", reason: "victory")))
        different.shutdown()

        let afterEnd = makeLogTestSession(store, raidId: "raid-b")
        XCTAssertEqual(afterEnd.logLines, [])
        afterEnd.shutdown()
        let previous = makeLogTestSession(store, raidId: "raid-a")
        XCTAssertEqual(previous.logLines, [])
        previous.shutdown()
    }

    func testRaidOrientationLockAndStaleDismiss() {
        var state = RaidOrientationState()
        XCTAssertEqual(state.mode, .play)

        XCTAssertEqual(state.raidPresented(id: "sandbox"), .raid)
        XCTAssertEqual(state.mode, .raid)
        XCTAssertEqual(state.foregroundMode(raidPresented: true), .raid)

        // Resume replaces the cover with a new presentation of the same raid.
        XCTAssertEqual(state.raidPresented(id: "raid-a"), .raid)
        XCTAssertFalse(state.raidDismissed(id: "sandbox"), "stale dismiss must not unlock the replacement")
        XCTAssertEqual(state.mode, .raid)
        XCTAssertEqual(state.presentationID, "raid-a")

        XCTAssertTrue(state.raidDismissed(id: "raid-a"))
        XCTAssertEqual(state.mode, .play)
        XCTAssertNil(state.presentationID)
        XCTAssertEqual(state.foregroundMode(raidPresented: false), .play)

        // A dismiss with no presentation id closes the current raid.
        state.raidPresented(id: "raid-b")
        XCTAssertTrue(state.raidDismissed(id: nil))
        XCTAssertEqual(state.mode, .play)
    }

    func testRaidOrientationChoiceStaysLandscape() {
        XCTAssertEqual(RaidOrientationChoice.raidMask, .landscape)
        XCTAssertEqual(RaidOrientationChoice.exitGeometry, .portrait)
    }
}
