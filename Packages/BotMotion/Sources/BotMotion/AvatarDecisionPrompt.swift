import Foundation

private func escapedTurn(_ text: String) -> String {
    text.replacingOccurrences(of: "<|", with: "<\u{200b}|")
        .replacingOccurrences(of: "<think>", with: "<\u{200b}think>")
        .replacingOccurrences(of: "</think>", with: "<\u{200b}/think>")
}

public struct AvatarTurn: Codable, Sendable {
    public let role: String
    public let text: String

    public init(user: Bool, text: String) {
        role = user ? "user" : "assistant"
        self.text = escapedTurn(text)
    }
}

/// 仅含工具名和在册形象，不接收自定义名称、个签、工作站或会话标识。
public struct AvatarDecisionMember: Equatable, Sendable {
    public let agent: String
    public let character: String
    public let personality: String
    public let state: String

    public init(agent: String, character: String, personality: String, state: String) {
        self.agent = agent
        self.character = character
        self.personality = personality
        self.state = state
    }
}

public struct AvatarDecisionTurn: Equatable, Sendable {
    public let role: String
    public let agent: String
    public let text: String
    public let audience: [String]

    public init(role: String, agent: String, text: String, audience: [String] = []) {
        self.role = role
        self.agent = agent
        self.text = text
        self.audience = audience
    }
}

public struct AvatarDecisionInput: Equatable, Sendable {
    public let scene: String
    public let member: AvatarDecisionMember
    public let peers: [AvatarDecisionMember]
    public let turns: [AvatarDecisionTurn]

    public init(scene: String, member: AvatarDecisionMember, peers: [AvatarDecisionMember], turns: [AvatarDecisionTurn]) {
        self.scene = scene
        self.member = member
        self.peers = peers
        self.turns = turns
    }

    private static let group = Set(["codex", "claude", "pi"])
    private static let direct = group.union(["omp", "devin", "opencode", "grok", "agy"])
    private static let characters = Set(CabinCatalog.groups.flatMap { $0 }.map(CabinCatalog.name))

    public func valid() -> Bool {
        guard scene == "direct" || scene == "group", (scene == "direct") == peers.isEmpty,
              peers.count <= 2, (1...8).contains(turns.count) else { return false }
        let tools = scene == "direct" ? Self.direct : Self.group
        var roles = ["user": "user"]
        for person in [member] + peers {
            guard tools.contains(person.agent), roles[person.agent] == nil,
                  Self.characters.contains(person.character),
                  ["calm", "curious", "energetic", "social"].contains(person.personality),
                  ["idle", "working"].contains(person.state) else { return false }
            roles[person.agent] = person.agent == member.agent ? "assistant" : "peer"
        }
        return turns.allSatisfy { turn in
            roles[turn.agent] == turn.role && turn.text.utf16.count <= 4096 &&
                !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                turn.audience.allSatisfy { roles[$0] != nil } && Set(turn.audience).count == turn.audience.count
        }
    }

    /// Daily 只认识 user 和 assistant。同伴发言不能被改写成本人的回复，也不触发旧问题重播。
    public var dailyTurns: [AvatarTurn] {
        guard valid(), turns.last?.role != "peer" else { return [] }
        return turns.compactMap { turn in
            turn.role == "peer" ? nil : AvatarTurn(user: turn.role == "user", text: turn.text)
        }
    }
}

public struct AvatarDecisionChoice: Equatable, Sendable {
    public let intent: String
    public let target: String?
    public let intensity: Double

    public init(intent: String, target: String?, intensity: Double) {
        self.intent = intent
        self.target = target
        self.intensity = intensity
    }

    public var clip: String? {
        guard target != nil, (0.01...1).contains(intensity) else { return nil }
        return AvatarDecisionPrompt.clip(for: intent)
    }

    public func gaze(in input: AvatarDecisionInput) -> (x: Double, y: Double)? {
        guard clip != nil, let target else { return nil }
        switch target {
        case "user": return (0, 0.65 * intensity)
        case "self": return (0, -0.2 * intensity)
        default:
            guard let position = input.peers.firstIndex(where: { $0.agent == target }), position < 2 else { return nil }
            return ((position == 0 ? -0.95 : 0.95) * intensity, 0)
        }
    }
}

/// Swift 字典没有顺序保证。选项次序固定为 Daily 和 Social 的训练顺序。
public struct AvatarDecisionPrompt: Sendable {
    private struct QuestionSet: Decodable {
        struct Question: Decodable {
            let type: String?
            let instructions: String
            let criteria: [String: String]

            func suffix(_ labels: [String]) -> String? {
                guard criteria.count == labels.count, !instructions.isEmpty else { return nil }
                var suffix = "\n\n\nQUESTION:\n" + instructions + "\n\nOptions:\n"
                for (i, label) in labels.enumerated() {
                    guard let text = criteria[label], !text.isEmpty, let code = UnicodeScalar(65 + i) else { return nil }
                    suffix += "\(code) \(text)\n"
                }
                return suffix + "\nReply with the option code only.<|im_end|>\n<|im_start|>assistant\n<think></think>"
            }
        }
        let intent: Question
        let expression: Question?
    }

    public static let labels = [
        "quiet", "listen", "ack", "clarify", "ponder", "search", "insight", "doubt",
        "caution", "wait", "apology", "comfort", "encourage", "retry", "relief", "celebrate",
        "thanks", "welcome", "rest", "refocus", "play", "challenge", "invite", "share"
    ]
    public static let expressions = ["none"] + ["user", "self", "peer1", "peer2"].flatMap { seat in
        ["soft", "normal", "strong"].map { "\(seat)_\($0)" }
    }
    private static let clips: [String?] = [
        nil, "peek", "nod", "confused", "thinking", "search", "surprised", "peek_right",
        "scared", "coffee", "bow", "love", "clap", "salute", "stretch", "celebrate",
        "shy", "wave", "sleep_yawn", "read", "laugh", "proud", "dance", "done"
    ]
    public static func clip(for intent: String) -> String? {
        guard let index = labels.firstIndex(of: intent) else { return nil }
        return clips[index]
    }

    private static let start = "<|startoftext|><|im_start|>user\n"
    private let intent: String
    private let expression: String?
    public var social: Bool { expression != nil }

    public init?(metadata: String) {
        guard let config = try? JSONDecoder().decode(QuestionSet.self, from: Data(metadata.utf8)),
              let intent = config.intent.suffix(Self.labels) else { return nil }
        self.intent = intent
        if let question = config.expression {
            guard config.intent.type == "choice", question.type == "choice",
                  let suffix = question.suffix(Self.expressions) else { return nil }
            expression = suffix
        } else {
            guard config.intent.type == nil || config.intent.type == "choice" else { return nil }
            expression = nil
        }
    }

    public func select(_ history: [AvatarTurn], choose: (String) -> Int) -> String? {
        selectDailyIntent(history, choose: choose).flatMap(Self.clip)
    }

    public func selectDailyIntent(_ history: [AvatarTurn], choose: (String) -> Int) -> String? {
        guard !social else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var turns = history.suffix(8)
        while !turns.isEmpty {
            guard let payload = try? encoder.encode(["turns": Array(turns)]) else { return nil }
            let body = String(decoding: payload, as: UTF8.self).replacingOccurrences(of: "\" : ", with: "\": ")
            let result = choose(Self.start + body + intent)
            if result == -2 {
                turns = turns.dropFirst()
                continue
            }
            return Self.labels.indices.contains(result) ? Self.labels[result] : nil
        }
        return nil
    }

    /// 只固定字段次序和缩进。包含公开正文在内的每个字符串都由 JSONEncoder 转义。
    private func prefix(_ input: AvatarDecisionInput, from start: Int) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        func string(_ value: String) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        func object(_ fields: [(String, String)], _ indent: String) -> String {
            let lines = fields.map { "\(indent)  \"\($0.0)\": \($0.1)" }.joined(separator: ",\n")
            return "{\n" + lines + "\n" + indent + "}"
        }
        func array(_ elements: [String], _ indent: String) -> String {
            if elements.isEmpty { return "[]" }
            return "[\n" + elements.map { indent + "  " + $0 }.joined(separator: ",\n") + "\n" + indent + "]"
        }
        func person(_ member: AvatarDecisionMember, _ indent: String) throws -> String {
            try object([("agent", string(member.agent)), ("character", string(member.character)),
                        ("personality", string(member.personality)), ("state", string(member.state))], indent)
        }
        let peers = try input.peers.map { try person($0, "    ") }
        let turns = try input.turns[start...].map { turn in
            try object([("role", string(turn.role)), ("agent", string(turn.agent)),
                        ("text", string(escapedTurn(turn.text))), ("audience", array(turn.audience.map(string), "      "))], "    ")
        }
        let state = try object([("scene", string(input.scene)), ("self", person(input.member, "  ")),
                                ("peers", array(peers, "  ")), ("turns", array(turns, "  "))], "")
        return Self.start + state
    }

    /// 两题共用同一快照。任一题超长时移除最早的整条消息，从第一题重新判断。
    public func select(_ input: AvatarDecisionInput, choose: (String, Int) -> Int) -> AvatarDecisionChoice? {
        guard let expression, input.valid() else { return nil }
        for first in input.turns.indices {
            guard let state = try? prefix(input, from: first) else { return nil }
            let answer = choose(state + intent, Self.labels.count)
            if answer == -2 { continue }
            guard Self.labels.indices.contains(answer) else { return nil }
            let action = Self.labels[answer]
            if action == "quiet" { return AvatarDecisionChoice(intent: action, target: nil, intensity: 0) }
            let pose = choose(state + expression, Self.expressions.count)
            if pose == -2 { continue }
            guard Self.expressions.indices.contains(pose) else { return nil }
            let key = Self.expressions[pose]
            let target: String? = switch key.split(separator: "_").first {
            case "user": "user"
            case "self": "self"
            case "peer1": input.peers.first?.agent
            case "peer2": input.peers.count == 2 ? input.peers[1].agent : nil
            default: nil
            }
            let intensity = key.hasSuffix("_soft") ? 0.35 : (key.hasSuffix("_normal") ? 0.60 : 1.0)
            return AvatarDecisionChoice(intent: action, target: target, intensity: target == nil ? 0 : intensity)
        }
        return nil
    }
}
