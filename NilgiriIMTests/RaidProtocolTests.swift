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
}
