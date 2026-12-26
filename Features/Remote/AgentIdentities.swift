import Foundation
import Observation
import BotMotion

struct AgentIdentity: Equatable, Sendable {
    var tool: String
    var portrait: Int
    var name: String
    var bio: String
    var growth: AvatarGrowth
    var friends: [String: Int] = [:]

    static func decisionMember(tool: String, identity: AgentIdentity?, state: String) -> AvatarDecisionMember {
        let name = tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let agent = switch name {
        case "antigravity": "agy"
        case "claude-code": "claude"
        default: name
        }
        let character = CabinCatalog.name(identity?.portrait ?? PixelStack.defaultSlot(for: agent))
        let growth = identity?.growth ?? AvatarGrowth(seed: AvatarKey.seed(character))
        return AvatarDecisionMember(agent: agent, character: character, personality: growth.personality, state: state)
    }

    init(tool: String, portrait: Int? = nil, name: String = "", bio: String = "", growth: AvatarGrowth? = nil) {
        self.tool = tool
        self.portrait = portrait.flatMap(CabinCatalog.restored) ?? PixelStack.defaultSlot(for: tool)
        self.name = name.isEmpty ? tool : name
        self.bio = bio
        self.growth = growth ?? AvatarGrowth(seed: Int32.random(in: .min ... .max))
    }
}

/// 普通会话与群内未绑定的成员分别存储。所有实例共用失效通知，避免切换页面读到旧资料。
@MainActor @Observable
final class AgentIdentities {
    nonisolated static let defaultsKey = "conversation-avatars"
    private static let updates = Revision()
    @Observable fileprivate final class Revision { var value = 0 }
    private typealias Records = [String: [String: Any]]
    private let defaults: UserDefaults
    private let catalog: String
    let stationId: String

    init(stationId: String, defaults: UserDefaults = .standard, groupMembers: Bool = false) {
        self.catalog = groupMembers ? "group-member-avatars" : Self.defaultsKey
        self.stationId = stationId
        self.defaults = defaults
        if defaults.object(forKey: "avatar-start-day") == nil {
            defaults.set(AvatarGrowth.day(), forKey: "avatar-start-day")
        }
    }

    nonisolated static func key(tool: String, conversation: String, sid: String) -> String {
        AvatarKey.key(tool: tool, conversation: conversation, sid: sid)
    }

    private var prefix: String { "\(stationId.utf16.count):\(stationId):" }

    private func records() -> Records {
        _ = Self.updates.value
        return defaults.dictionary(forKey: catalog) as? Records ?? [:]
    }

    private func write(_ values: Records) {
        defaults.set(values, forKey: catalog)
        Self.updates.value &+= 1
    }

    private func legacy(_ key: String, tool: String) -> String? {
        let old = catalog == Self.defaultsKey ? AvatarKey.legacyKey(key, tool: tool) : key
        return old.map { "\(stationId)/\($0)" }
    }

    private nonisolated static func read(_ row: [String: Any]?, tool: String, key: String, defaults: UserDefaults) -> AgentIdentity? {
        guard let row, let raw = row["avatar"] as? Int, let portrait = CabinCatalog.restored(raw) else { return nil }
        let born = row["born"] as? Int ?? defaults.object(forKey: "avatar-start-day") as? Int ?? AvatarGrowth.day()
        let growth = AvatarGrowth(record: row["growth"] as? String, fallback: AvatarKey.seed(key),
                                  days: AvatarGrowth.day() - max(-999_999, born))
        var result = AgentIdentity(tool: tool, portrait: portrait, name: row["name"] as? String ?? tool,
                                   bio: row["bio"] as? String ?? "", growth: growth)
        result.friends = row["friends"] as? [String: Int] ?? [:]
        return result
    }

    func getOrNull(_ sessionKey: String, tool: String) -> AgentIdentity? {
        guard !sessionKey.isEmpty, !stationId.isEmpty else { return nil }
        let table = records()
        let row = table[prefix + sessionKey] ?? legacy(sessionKey, tool: tool).flatMap { table[$0] }
        return Self.read(row, tool: tool, key: prefix + sessionKey, defaults: defaults)
    }

    func draftOrDefault(_ sessionKey: String, tool: String) -> AgentIdentity {
        getOrNull(sessionKey, tool: tool) ?? AgentIdentity(tool: tool, name: catalog == Self.defaultsKey ? tool : tool.capitalized)
    }

    func save(_ sessionKey: String, _ item: AgentIdentity) {
        guard !stationId.isEmpty, !sessionKey.isEmpty, CabinCatalog.valid(item.portrait) else { return }
        var rows = records()
        let key = prefix + sessionKey
        let old = legacy(sessionKey, tool: item.tool).flatMap { rows.removeValue(forKey: $0) }
        var row = rows[key] ?? old ?? [:]
        let name = String(item.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        if row["born"] == nil {
            row["born"] = row.isEmpty ? AvatarGrowth.day() - item.growth.ageDays : defaults.integer(forKey: "avatar-start-day")
        }
        row["avatar"] = item.portrait
        row["tool"] = item.tool
        row["name"] = name.isEmpty ? item.tool : name
        row["bio"] = String(item.bio.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        row["growth"] = item.growth.record
        row["friends"] = item.friends
        rows[key] = row
        write(rows)
    }

    func clear(_ sessionKey: String) {
        guard !sessionKey.isEmpty else { return }
        var rows = records()
        rows.removeValue(forKey: prefix + sessionKey)
        if catalog != Self.defaultsKey {
            rows.removeValue(forKey: "\(stationId)/\(sessionKey)")
        } else if let old = sessionKey.range(of: ":conv:") {
            rows.removeValue(forKey: "\(stationId)/\(sessionKey[old.upperBound...])")
        }
        for key in rows.keys.filter({ $0.hasPrefix(prefix) }) {
            guard var friends = rows[key]?["friends"] as? [String: Int], friends.removeValue(forKey: sessionKey) != nil else { continue }
            rows[key]?["friends"] = friends
        }
        write(rows)
    }

    func learn(_ sessionKey: String, tool: String, action: String) {
        guard let habit = AvatarHabit(tool: action), var item = getOrNull(sessionKey, tool: tool) else { return }
        item.growth.experience(habit, task: true)
        save(sessionKey, item)
    }

    func neighbors(except sessionKey: String) -> [(String, AgentIdentity)] {
        let table = defaults.dictionary(forKey: Self.defaultsKey) as? Records ?? [:]
        return table.compactMap { key, row -> (String, AgentIdentity)? in
            guard key.hasPrefix(prefix + "avatar2:"), key != prefix + sessionKey,
                  let person = Self.read(row, tool: row["tool"] as? String ?? "", key: key, defaults: defaults) else { return nil }
            return (String(key.dropFirst(prefix.count)), person)
        }.sorted { $0.1.name < $1.1.name }
    }

    /// 只让 Bridge 自动分配的新会话继承席位头像。手动邀请不会改写已有配置。
    func bindGroup(_ members: AgentIdentities, memberKey: String, tool: String, conversation: String, sid: String, automatic: Bool) {
        let target = Self.key(tool: tool, conversation: conversation, sid: sid)
        guard members.stationId == stationId, !sid.isEmpty, !conversation.isEmpty, !conversation.hasPrefix("_pending_"), !target.isEmpty,
              let person = members.getOrNull(memberKey, tool: tool) else { return }
        if automatic && getOrNull(target, tool: tool) == nil { save(target, person) }
        members.clear(memberKey)
    }

    func trackStart(tool: String, sid: String, instance: String) {
        guard !sid.isEmpty, !instance.isEmpty else { return }
        var rows = records()
        let key = prefix + Self.key(tool: tool, conversation: "", sid: sid)
        guard rows[key] != nil else { return }
        rows[key]?["instance"] = instance
        write(rows)
    }

    func promote(tool: String, conversation: String, sid: String, instance: String = "", observed: Bool = false) {
        let id = Self.key(tool: tool, conversation: conversation, sid: sid)
        let pending = Self.key(tool: tool, conversation: "", sid: sid)
        guard !id.isEmpty, id != pending else { return }
        var rows = records()
        let key = prefix + id
        var changed = false
        if let oldKey = legacy(id, tool: tool), var old = rows.removeValue(forKey: oldKey) {
            old["tool"] = tool
            if rows[key] == nil { rows[key] = old }
            changed = true
        }
        if !pending.isEmpty, var item = rows[prefix + pending],
           observed || (!instance.isEmpty && item["instance"] as? String == instance) {
            rows.removeValue(forKey: prefix + pending)
            item.removeValue(forKey: "instance")
            if rows[key] == nil { rows[key] = item }
            for other in rows.keys.filter({ $0.hasPrefix(prefix) }) {
                guard var friends = rows[other]?["friends"] as? [String: Int], let visits = friends.removeValue(forKey: pending) else { continue }
                friends[id] = max(friends[id] ?? 0, visits)
                rows[other]?["friends"] = friends
            }
            changed = true
        }
        if changed { write(rows) }
    }

    nonisolated static func lookup(stationId: String, convId: String, sid: String, tool: String,
                                   defaults: UserDefaults = .standard) -> AgentIdentity? {
        let id = key(tool: tool, conversation: convId, sid: sid)
        guard !id.isEmpty, !stationId.isEmpty, let rows = defaults.dictionary(forKey: defaultsKey) as? Records else { return nil }
        let key = "\(stationId.utf16.count):\(stationId):\(id)"
        let row = rows[key] ?? AvatarKey.legacyKey(id, tool: tool).flatMap { rows["\(stationId)/\($0)"] }
        return read(row, tool: tool, key: key, defaults: defaults)
    }
}
