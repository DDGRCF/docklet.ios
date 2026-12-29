import Foundation
import BotMotion

/// D3 的输入只包含本页可见的公开正文、工具名和形象属性。首尾标记由训练模板定义。
struct D3Scene: Sendable {
    enum Error: Swift.Error { case tooLong }

    struct Member: Equatable, Sendable {
        let agent, character, personality, state: String

        init(agent: String, character: String, personality: String, state: String) {
            self.agent = agent
            self.character = character
            self.personality = personality
            self.state = state
        }

        init(tool: String, portrait: Int?, growth: AvatarGrowth?, working: Bool) {
            let name = tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // 工作站使用 antigravity，D3 训练词表使用 agy。
            let agent = name == "antigravity" ? "agy" : name
            let character = CabinCatalog.name(portrait ?? CabinCatalog.defaultSlot(for: name))
            let nature = growth ?? AvatarGrowth(seed: AvatarKey.seed(character))
            self.init(agent: agent, character: character, personality: nature.personality,
                      state: working ? "working" : "idle")
        }

        fileprivate var compact: String { "\(agent)/\(character)/\(personality)/\(state)" }
    }

    struct Turn: Sendable, Equatable {
        let role, agent: String
        var text: String
        var audience: [String] = []
    }

    struct Reaction: Equatable, Sendable {
        let action, target: String
        let intensity, x, y: Double
        var duration: Double { 0.75 + intensity }
    }

    let member: Member
    let peers: [Member]
    let turns: [Turn]

    private static let agents = Set(["codex", "claude", "pi"])
    private static let direct = agents.union(["omp", "devin", "opencode", "grok", "agy"])
    private static let characters = Set(CabinCatalog.groups.flatMap { $0 }.map(CabinCatalog.name))

    // 顺序按 questions.json 的 intent.criteria。首项 quiet 不安排动画。
    private static let actions = [
        "", "peek", "nod", "confused", "thinking", "search", "surprised", "peek_right",
        "scared", "coffee", "bow", "love", "clap", "salute", "stretch", "celebrate",
        "shy", "wave", "sleep_yawn", "read", "laugh", "proud", "dance", "done",
    ]

    static func allows(_ text: String) -> Bool {
        text.utf16.count <= 4096 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !text.contains(".docklet/attachments/")
    }

    private var valid: Bool {
        guard peers.count <= 2, (1...8).contains(turns.count) else { return false }
        let allowed = peers.isEmpty ? Self.direct : Self.agents
        var roles = ["user": "user"]
        for item in [member] + peers {
            guard allowed.contains(item.agent), roles[item.agent] == nil,
                  Self.characters.contains(item.character),
                  ["calm", "curious", "energetic", "social"].contains(item.personality),
                  ["idle", "working"].contains(item.state) else { return false }
            roles[item.agent] = item.agent == member.agent ? "assistant" : "peer"
        }
        return turns.allSatisfy {
            roles[$0.agent] == $0.role && Self.allows($0.text) && Set($0.audience).count == $0.audience.count &&
                $0.audience.allSatisfy { roles[$0] != nil }
        }
    }

    private func render(_ visible: [Turn]) throws -> String {
        var rows = [peers.isEmpty ? "direct" : "group", "self=" + member.compact]
        for (index, peer) in peers.enumerated() { rows.append("peer\(index + 1)=" + peer.compact) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        for turn in visible {
            let audience = turn.audience.isEmpty ? "" : "@" + turn.audience.joined(separator: ",")
            let text = String(decoding: try encoder.encode(turn.text), as: UTF8.self)
            rows.append("\(turn.role)/\(turn.agent)\(audience)=\(text)")
        }
        let state = rows.joined(separator: "\n").replacingOccurrences(of: "<|", with: "<¦")
        return "<|im_start|>" + state + "<|im_end|>"
    }

    /// fits 只执行随模型提供的分词器。先移除整条旧消息，最后一条才按 Unicode 标量截尾。
    func prompt(fits: @Sendable (String) async throws -> Bool) async throws -> String? {
        guard valid, let last = turns.last else { return nil }
        for start in turns.indices {
            try Task.checkCancellation()
            let input = try render(Array(turns[start...]))
            if try await fits(input) { return input }
        }
        var low = 0, high = last.text.unicodeScalars.count
        var result: String?
        while low + 1 < high {
            try Task.checkCancellation()
            let count = (low + high) / 2
            var turn = last
            turn.text = String(last.text.unicodeScalars.suffix(count))
            let input = try render([turn])
            if try await fits(input) {
                low = count
                if Self.allows(turn.text) { result = input }
            } else { high = count }
        }
        return result
    }

    func reaction(intent: Int, expression: Int) -> Reaction? {
        guard Self.actions.indices.contains(intent), intent != 0, (1...12).contains(expression) else { return nil }
        let level = [0.35, 0.60, 1.00][(expression - 1) % 3]
        let target: String, x: Double, y: Double
        switch (expression - 1) / 3 {
        case 0: (target, x, y) = ("user", 0, 0.65)
        case 1: (target, x, y) = ("self", 0, -0.20)
        case 2 where !peers.isEmpty: (target, x, y) = (peers[0].agent, -0.95, 0)
        case 3 where peers.count == 2: (target, x, y) = (peers[1].agent, 0.95, 0)
        default: return nil
        }
        return Reaction(action: Self.actions[intent], target: target, intensity: level, x: x * level, y: y * level)
    }
}
