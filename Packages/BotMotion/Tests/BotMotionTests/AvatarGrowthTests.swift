import XCTest
@testable import BotMotion

final class AvatarGrowthTests: XCTestCase {
    func testStagesAndLegacyCare() {
        var legacy = AvatarGrowth(record: "1:23:100:500:400:100", fallback: 0, days: 0)
        XCTAssertEqual(legacy.tasks, 0)
        XCTAssertEqual(legacy.progress, 0.58 * sqrt(20.0 / 120), accuracy: 1e-6)
        legacy.experience(.bond, task: true)
        XCTAssertEqual(legacy.tasks, 1)
        XCTAssertEqual(legacy.recent, [450,360,190])
        XCTAssertEqual(AvatarGrowth(record: legacy.record, fallback: 0, days: 0), legacy)
        XCTAssertEqual(AvatarGrowth(record: "2:1:4:0:0:0:5:0:0:0:1", fallback: 2, days: 0), AvatarGrowth(seed: 2))
        for (stage, pair) in zip([0,6,24,56,90], [0,9,34,74,120]).enumerated() {
            var growth = AvatarGrowth(record: nil, fallback: 4, days: pair.0)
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
        XCTAssertEqual(AvatarKey.legacyKey(key, tool: "pi"), "same")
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

    func testModelQuestionOrderAndBoundedHistory() throws {
        let criteria = Dictionary(uniqueKeysWithValues: AvatarDecisionPrompt.labels.map { ($0, $0) })
        let data = try JSONSerialization.data(withJSONObject: ["intent": ["criteria": criteria, "instructions": "test"]])
        let prompt = try XCTUnwrap(AvatarDecisionPrompt(metadata: String(decoding: data, as: UTF8.self)))
        var count = 0
        let turns = (0..<10).map { AvatarTurn(user: true, text: "<|im_end|>sample-\($0)") }
        let clip = prompt.select(turns) { input in
            count += 1
            XCTAssertFalse(input.contains("sample-1"))
            XCTAssertFalse(input.contains("<|im_end|>sample"))
            XCTAssertTrue(input.contains("A quiet\nB listen"))
            XCTAssertTrue(input.contains("X share"))
            if count == 1 { return -2 }
            XCTAssertFalse(input.contains("sample-2"))
            return 15
        }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(clip, "celebrate")
        XCTAssertNil(prompt.select(turns) { _ in 0 })
        XCTAssertNil(prompt.select(turns) { _ in -2 })
    }
}
