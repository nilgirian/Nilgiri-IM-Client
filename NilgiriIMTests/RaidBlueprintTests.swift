import XCTest
@testable import NilgiriIM

final class RaidBlueprintTests: XCTestCase {
    func testRoom1202Parses() throws {
        let blueprint = try RaidBlueprint.parse(RaidBlueprint.room1202Text)
        XCTAssertEqual(blueprint.length, 1000)
        XCTAssertEqual(blueprint.width, 500)
        XCTAssertEqual(blueprint.startX, 0)
        XCTAssertEqual(blueprint.startZ, 250)
        XCTAssertEqual(blueprint.items.map(\.vnum), [21, 3033])
        XCTAssertEqual(blueprint.boss.vnum, 16004)
        XCTAssertEqual(blueprint.npcs.map(\.vnum), [3062])
        XCTAssertNil(blueprint.mapId)
    }

    func testOptionalMapId() throws {
        let text = """
        MAP 1000x500 spider_cave
        START 0,250
        BOSS VID#16004 1000,250
        """
        let blueprint = try RaidBlueprint.parse(text)
        XCTAssertEqual(blueprint.mapId, "spider_cave")
    }

    func testRejectsUnknownLine() {
        let text = """
        MAP 1000x500
        START 0,250
        BOSS VID#16004 1000,250
        TREE 1,1
        """
        XCTAssertThrowsError(try RaidBlueprint.parse(text))
    }

    func testSandboxSpawnMatchesProtocolSample() {
        let world = RaidWorld.room1202Sandbox(playerName: "Nilgirian")
        let player = world.entity(id: "player-1")
        XCTAssertEqual(player?.x, 2)
        XCTAssertEqual(player?.z, 250)
        XCTAssertEqual(player?.label, "Nilgirian")
        XCTAssertEqual(world.entity(id: "item-21")?.x, 250)
        XCTAssertEqual(world.entity(id: "item-21")?.z, 125)
        XCTAssertEqual(world.entity(id: "item-21")?.label, "a gold coin")
        XCTAssertEqual(world.entity(id: "item-21")?.keyword, "coin")
        XCTAssertEqual(world.entity(id: "item-3033")?.label, "a marble fountain")
        XCTAssertEqual(world.entity(id: "item-3033")?.keyword, "fountain")
        XCTAssertEqual(world.entity(id: "mob-3062")?.radius, 3)
        XCTAssertEqual(world.entity(id: "mob-3062")?.label, "the beastly fido")
        XCTAssertEqual(world.entity(id: "mob-3062")?.keyword, "fido")
        XCTAssertEqual(world.entity(id: "mob-16004")?.label, "the giant spider")
        XCTAssertEqual(world.entity(id: "mob-16004")?.keyword, "spider")
        XCTAssertEqual(world.entity(id: "mob-16004")?.x, 994)
        XCTAssertEqual(world.entity(id: "mob-16004")?.z, 250)
        XCTAssertEqual(world.map.heightCap, 50)
    }
}
