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

    init(tool: String, portrait: Int? = nil, name: String = "", bio: String = "", growth: AvatarGrowth? = nil) {
        self.tool = tool
        self.portrait = portrait.flatMap { CabinCatalog.valid($0) ? $0 : nil } ?? CabinCatalog.defaultSlot(for: tool)
        self.name = name.isEmpty ? tool : name
        self.bio = bio
        self.growth = growth ?? AvatarGrowth(seed: Int32.random(in: .min ... .max))
    }
}

/// 普通会话与群内未绑定的成员分别存储。所有实例共用失效通知，避免切换页面读到旧资料。
@MainActor @Observable
final class AgentIdentities {
    nonisolated static let defaultsKey = "docklet.avatars.sessions"
    private static let updates = Revision()
    @Observable fileprivate final class Revision { var value = 0 }
    private typealias Records = [String: [String: Any]]
    private let defaults: UserDefaults
    private let catalog: String
    let stationId: String

    init(stationId: String, defaults: UserDefaults = .standard, groupMembers: Bool = false) {
        self.catalog = groupMembers ? "docklet.avatars.groups" : Self.defaultsKey
        self.stationId = stationId
        self.defaults = defaults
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

    private static func read(_ row: [String: Any]?) -> AgentIdentity? {
        guard let row, let portrait = row["avatar"] as? Int, CabinCatalog.valid(portrait),
              let tool = row["tool"] as? String, !tool.isEmpty,
              let name = row["name"] as? String, !name.isEmpty,
              let bio = row["bio"] as? String, let friends = row["friends"] as? [String: Int],
              let born = row["born"] as? Int, let record = row["growth"] as? String,
              let growth = AvatarGrowth(record: record, days: AvatarGrowth.day() - max(-999_999, born)) else { return nil }
        var result = AgentIdentity(tool: tool, portrait: portrait, name: name, bio: bio, growth: growth)
        result.friends = friends
        return result
    }

    func getOrNull(_ sessionKey: String, tool: String) -> AgentIdentity? {
        guard !sessionKey.isEmpty, !stationId.isEmpty, let item = Self.read(records()[prefix + sessionKey]),
              item.tool.lowercased() == tool.lowercased() else { return nil }
        return item
    }

    func save(_ sessionKey: String, _ item: AgentIdentity) {
        guard !stationId.isEmpty, !sessionKey.isEmpty, CabinCatalog.valid(item.portrait) else { return }
        var rows = records()
        let key = prefix + sessionKey
        var row: [String: Any] = [:]
        if let existing = rows[key], Self.read(existing) != nil {
            row["born"] = existing["born"]
            row["instance"] = existing["instance"]
        } else {
            row["born"] = AvatarGrowth.day() - item.growth.ageDays
        }
        let name = String(item.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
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
                  let person = Self.read(row) else { return nil }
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
        guard Self.read(rows[key]) != nil else { return }
        rows[key]?["instance"] = instance
        write(rows)
    }

    func promote(tool: String, conversation: String, sid: String, instance: String = "", observed: Bool = false) {
        let id = Self.key(tool: tool, conversation: conversation, sid: sid)
        let pending = Self.key(tool: tool, conversation: "", sid: sid)
        guard !id.isEmpty, id != pending else { return }
        var rows = records()
        let key = prefix + id
        if !pending.isEmpty, var item = rows[prefix + pending], Self.read(item) != nil,
           observed || (!instance.isEmpty && item["instance"] as? String == instance) {
            rows.removeValue(forKey: prefix + pending)
            item.removeValue(forKey: "instance")
            if Self.read(rows[key]) == nil { rows[key] = item }
            for other in rows.keys.filter({ $0.hasPrefix(prefix) }) {
                guard var friends = rows[other]?["friends"] as? [String: Int], let visits = friends.removeValue(forKey: pending) else { continue }
                friends[id] = max(friends[id] ?? 0, visits)
                rows[other]?["friends"] = friends
            }
            write(rows)
        }
    }
}
