import Foundation

public enum AvatarHabit: Int, CaseIterable, Sendable {
    case study, train, bond

    public init?(tool: String) {
        let terms = Set(tool.lowercased().split { !$0.isLetter })
        if !terms.isDisjoint(with: ["test", "tests", "build", "compile", "checks", "verify", "command", "exec", "execute", "edit", "write", "patch", "bash", "shell", "train", "editfile", "writefile"]) {
            self = .train
        } else if !terms.isDisjoint(with: ["agent", "subagent", "collaboration", "group", "bond", "delegate"]) {
            self = .bond
        } else if !terms.isDisjoint(with: ["read", "search", "web", "fetch", "view", "grep", "glob", "list", "study", "readfile", "websearch", "webfetch"]) {
            self = .study
        } else { return nil }
    }
}

/// 与 Android Growth 的档案和阶段公式一致。日历日期、计数均为本机数据。
public struct AvatarGrowth: Equatable, Sendable {
    public let seed: Int32
    public private(set) var steps = 0
    public private(set) var tasks = 0
    public private(set) var ageDays = 0
    public private(set) var recent = [0, 0, 0]
    public private(set) var lifetime = [0, 0, 0]
    private static let limit = 999_999

    public init(seed: Int32) { self.seed = seed }

    /// 与 Android Temperament 一致，使用 Kotlin Random(Int) 的前三次取样。
    /// 固定种子决定天性，近期的学习、训练和互动分别影响三种性格倾向。
    public var personality: String {
        var x = UInt32(bitPattern: seed)
        var y = UInt32(bitPattern: seed >> 31)
        var z: UInt32 = 0, w: UInt32 = 0, v = ~x
        var counter = (x << 10) ^ (y >> 4)
        func sample() -> Float {
            let t = x ^ (x >> 2)
            (x, y, z, w, v) = (y, z, w, v, t ^ (t << 1) ^ v ^ (v << 4))
            counter &+= 362437
            return Float((v &+ counter) >> 8) / 16_777_216
        }
        for _ in 0..<64 { _ = sample() }
        func trait(_ habit: AvatarHabit) -> Float {
            let base = sample()
            return base + (1 - base) * Float(recent[habit.rawValue]) * 0.0003
        }
        let curiosity = trait(.study), energy = trait(.train), sociability = trait(.bond)
        let top = max(curiosity, energy, sociability)
        if top < 0.55 { return "calm" }
        if top == curiosity { return "curious" }
        return top == energy ? "energetic" : "social"
    }

    public init(record: String?, fallback: Int32, days: Int) {
        self.init(seed: fallback)
        ageDays = min(Self.limit, max(0, days))
        guard let record else { return }
        let fields = record.split(separator: ":", omittingEmptySubsequences: false)
        let old = fields.count == 6 && fields.first == "1"
        let n = fields.compactMap { Int($0) }
        guard old || (fields.count == 11 && fields.first == "2"),
              n.count == fields.count, let seed = Int32(exactly: n[1]),
              (0...Self.limit).contains(n[2]), n[3...5].allSatisfy({ (0...1000).contains($0) }),
              old || (n[6...9].allSatisfy { (0...n[2]).contains($0) }
                && n[7...9].reduce(0, +) <= n[2] && (0...Self.limit).contains(n[10])) else { return }
        let age = ageDays
        self.init(seed: seed)
        ageDays = max(age, old ? 0 : n[10])
        steps = n[2]
        recent = Array(n[3...5])
        if !old {
            tasks = n[6]
            lifetime = Array(n[7...9])
        }
    }

    public var record: String {
        var fields = [2, Int(seed), steps]
        fields.append(contentsOf: recent)
        fields.append(tasks)
        fields.append(contentsOf: lifetime)
        fields.append(ageDays)
        return fields.map { String($0) }.joined(separator: ":")
    }

    public var progress: Double {
        let care = Double(min(80, steps - tasks)) * 0.25
        return 0.42 * sqrt(min(1, Double(ageDays) / 90)) + 0.58 * sqrt(min(1, (Double(tasks) + care) / 120))
    }
    public var stage: Int { [0.16, 0.40, 0.66, 0.90].filter { progress >= $0 }.count }
    public var preference: AvatarHabit? {
        guard steps > 0, let highest = recent.max(), let index = recent.firstIndex(of: highest) else { return nil }
        return AvatarHabit(rawValue: index)
    }

    public mutating func experience(_ activity: AvatarHabit, task: Bool = false) {
        recent = recent.map { ($0 * 9 + 5) / 10 }
        recent[activity.rawValue] += 100
        if steps < Self.limit {
            steps += 1
            lifetime[activity.rawValue] += 1
            if task { tasks += 1 }
        }
    }

    public static func day(_ date: Date = Date(), calendar: Calendar = .current) -> Int {
        // 同一时区的本地日期差，夏令时切换的短日和长日都算一天。
        let epoch = calendar.startOfDay(for: Date(timeIntervalSince1970: 0))
        return calendar.dateComponents([.day], from: epoch, to: calendar.startOfDay(for: date)).day ?? 0
    }
}

public enum AvatarKey {
    public static func key(tool: String, conversation: String, sid: String) -> String {
        let agent = tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let conversation = conversation.trimmingCharacters(in: .whitespacesAndNewlines)
        let sid = sid.trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.isEmpty { return "" }
        let prefix = "avatar2:\(agent.utf16.count):\(agent):"
        if !conversation.isEmpty, !conversation.hasPrefix("_pending_") { return prefix + "conv:" + conversation }
        return sid.isEmpty ? "" : prefix + "sid:" + sid
    }

    public static func legacyKey(_ key: String, tool: String) -> String? {
        let prefix = Self.key(tool: tool, conversation: "*", sid: "").dropLast()
        guard !prefix.isEmpty, key.hasPrefix(prefix) else { return nil }
        let original = String(key.dropFirst(prefix.count))
        return original.hasPrefix("avatar2:") ? nil : original
    }

    public static func seed(_ key: String) -> Int32 {
        key.utf16.reduce(Int32.zero) { $0 &* 31 &+ Int32($1) }
    }
}

/// 所有可见伙伴在同一采样时刻复用姿态，首次订阅及长间隔后重新取基准。
public struct AvatarBalance: Sendable {
    public private(set) var x = 0.0, y = 0.0, depth = 0.0
    private var offset = 0.0, time: Double?
    public init() {}

    public mutating func sample(t: Double, gravityX: Double, gravityY: Double, ax: Double, ay: Double, az: Double) {
        guard [t, gravityX, gravityY, ax, ay, az].allSatisfy(\.isFinite) else { return }
        if let time, t <= time { return }
        if time == nil || t - (time ?? t) > 0.35 {
            offset = gravityY
            x = 0
            y = 0
            depth = 0
            time = t
            return
        }
        let alpha = 1 - exp(-10 * (t - (time ?? t)))
        func limited(_ value: Double) -> Double { min(1, max(-1, value)) }
        x += (limited(gravityX - ax * 0.72) - x) * alpha
        y += (limited(offset - gravityY + ay * 0.72) - y) * alpha
        depth += (limited(az * 1.5) - depth) * alpha
        time = t
    }
}
