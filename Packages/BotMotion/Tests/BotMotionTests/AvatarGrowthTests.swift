import XCTest
@testable import BotMotion

final class AvatarGrowthTests: XCTestCase {
    func testStagesAndCare() throws {
        var growth = try XCTUnwrap(AvatarGrowth(record: "2:23:100:500:400:100:0:50:40:10:0", days: 0))
        XCTAssertEqual(growth.tasks, 0)
        XCTAssertEqual(growth.progress, 0.58 * sqrt(20.0 / 120), accuracy: 1e-6)
        growth.experience(.bond, task: true)
        XCTAssertEqual(growth.tasks, 1)
        XCTAssertEqual(growth.recent, [450,360,190])
        XCTAssertEqual(AvatarGrowth(record: growth.record, days: 0), growth)
        XCTAssertNil(AvatarGrowth(record: "1:23:100:500:400:100", days: 0))
        XCTAssertNil(AvatarGrowth(record: "2:1:4:0:0:0:5:0:0:0:1", days: 0))
        for (stage, pair) in zip([0,6,24,56,90], [0,9,34,74,120]).enumerated() {
            var growth = try XCTUnwrap(AvatarGrowth(record: AvatarGrowth(seed: 4).record, days: pair.0))
            for _ in 0..<pair.1 { growth.experience(.study, task: true) }
            XCTAssertEqual(growth.stage, stage)
        }
        XCTAssertEqual(AvatarHabit(tool: "apply_patch"), .train)
        XCTAssertEqual(AvatarHabit(tool: "read_file"), .study)
        XCTAssertEqual(AvatarHabit(tool: "spawn_agent"), .bond)
        XCTAssertNil(AvatarHabit(tool: "weather"))
    }

    func testKeysSeparateToolsAndPendingInstances() {
        let key = AvatarKey.key(tool: " Pi ", conversation: "same", sid: "sid")
        XCTAssertEqual(key, "avatar2:2:pi:conv:same")
        XCTAssertNotEqual(key, AvatarKey.key(tool: "codex", conversation: "same", sid: "sid"))
        XCTAssertNotEqual(key, AvatarKey.key(tool: "pi", conversation: "_pending_25", sid: "same"))
        XCTAssertEqual(AvatarKey.key(tool: "pi", conversation: "", sid: ""), "")
    }

    func testMotionGapResetsInertia() {
        var sensor = AvatarBalance()
        sensor.sample(t: 0, gravityX: 0, gravityY: 0.6, ax: 0, ay: 0, az: 0)
        sensor.sample(t: 0.2, gravityX: 0.8, gravityY: 0.6, ax: -0.4, ay: 0, az: 1)
        XCTAssertGreaterThan(sensor.x, 0.6)
        XCTAssertEqual(sensor.y, 0)
        XCTAssertGreaterThan(sensor.depth, 0)
        sensor.sample(t: 1.1, gravityX: 0, gravityY: 0, ax: 2, ay: 2, az: 2)
        XCTAssertEqual(sensor.x, 0)
        XCTAssertEqual(sensor.depth, 0)
    }
}
