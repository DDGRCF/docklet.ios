import XCTest
@testable import BotMotion

final class CabinPlayTests: XCTestCase {
    func testCatalogAndSavedSlots() {
        XCTAssertEqual(CabinCatalog.groups.map(\.count), [3,3,3,3])
        let slots = CabinCatalog.groups.flatMap { $0 }
        XCTAssertEqual(Set(slots).count,12)
        XCTAssertTrue(slots.allSatisfy(CabinCatalog.valid))
        XCTAssertEqual(slots.filter(CabinCatalog.usesAtlas).count, 9)
        XCTAssertEqual(Set(slots.map(CabinCatalog.name)).count, 12)
        XCTAssertEqual(CabinCatalog.background(31), 0xFFE2F4DF)
        XCTAssertEqual(CabinCatalog.background(4), PixelStack.character(slot: 4).bgArgb)
        XCTAssertTrue(CabinCatalog.valid(1))
        XCTAssertFalse(CabinCatalog.valid(6000))
        XCTAssertEqual(CabinCatalog.name(36), "sprout")
    }

    func testHandsAndBodyHaveSeparateReactions() {
        var game = CabinPlay(count: 2)
        let lead = game.players[0]
        for side in [-1.0, 1.0] {
            game.touch(x: lead.x + side * 16, y: lead.y - 22)
            XCTAssertEqual(game.players[0].clip, side < 0 ? .waveLeft : .waveRight)
            game.advance(seconds: 0.04, mode: .chat)
            XCTAssertEqual(game.players[0].lift, 0)
        }
        game.touch(x: lead.x, y: lead.y - 22)
        game.advance(seconds: 0.04, mode: .chat)
        XCTAssertGreaterThan(game.players[0].lift, 0)
    }

    func testPlayAndTapEachEar() {
        var game = CabinPlay(count: 3)
        game.advance(seconds: 0.04, mode: .chat)
        let lead = game.players[0]
        game.touch(x: lead.x-12,y: lead.y-50)
        XCTAssertEqual(game.players[0].clip,.earLeft)
        game.touch(x: lead.x+12,y: lead.y-50)
        XCTAssertEqual(game.players[0].clip,.earRight)
        game.touch(x: 380, y: 221)
        var peak = 0.0
        for _ in 0..<400 {
            game.advance(seconds: 0.02,mode: .chat)
            peak = max(game.height,peak)
            for actor in game.players {
                XCTAssertTrue((46...338).contains(actor.x))
                XCTAssertTrue((121...209).contains(actor.y))
                XCTAssertLessThanOrEqual(hypot((actor.x-192)/153, (actor.y-159)/51), 1.001)
                XCTAssertTrue((0...15).contains(actor.frame))
            }
        }
        XCTAssertGreaterThan(peak,20)
        XCTAssertEqual(game.passes,3)
    }
}
