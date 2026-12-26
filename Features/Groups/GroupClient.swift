import Foundation
import Observation

struct GroupMessage: Identifiable {
    let fields: Fields
    var id: Int { fields.number("seq") }
    var kind: String { fields.string("kind") }
    var text: String { fields.string("text") }
    var author: String { fields.string("author") }
    var mentions: [String] { fields["mentions"] as? [String] ?? [] }
}

struct AgentRoom: Identifiable {
    let fields: Fields
    var id: String { fields.string("id") }
    var name: String { fields.string("name") }
    var members: [String] { fields["members"] as? [String] ?? [] }
    var revision: Int { fields.number("revision") }
    var stage: String { fields.string("stage") }
    var run: String { fields.string("run_id") }
    var posts: [GroupMessage] { fields.rows("posts").map { GroupMessage(fields: $0) } }

    func avatarKey(_ tool: String) -> String { "\(id)/\(tool)" }

    var typing: [String] {
        guard !run.isEmpty else { return [] }
        let turn = posts.filter { $0.fields.string("request_id") == run }
        guard let question = turn.first(where: { $0.kind == "question" }) else { return [] }
        let invited = question.mentions.isEmpty ? members : question.mentions
        if stage == "answer" {
            return invited.filter { tool in !turn.contains { $0.author == tool } }
        }
        return turn.first(where: { $0.kind == "answer" }).map { [$0.author] } ?? []
    }

    // 目标按成员顺序去重。未知成员不能退化成全员广播。
    func targets(_ text: String, selected: Set<String>) -> [String]? {
        var result = selected
        for match in text.matches(of: #/(?:^|[\s,，。、:：;；!?！？])[@＠]([a-zA-Z0-9_-]*)/#) {
            result.insert(match.1.lowercased())
        }
        guard result.isSubset(of: members) else { return nil }
        return members.filter { result.contains($0) }
    }
}

// 只依赖已配对通道，群内请求不进入普通会话的输入或时间线。
@MainActor @Observable
final class GroupClient {
    private(set) var rooms: [AgentRoom] = []
    private(set) var room: AgentRoom?
    private(set) var available: [String] = []
    private(set) var busy = false
    private(set) var offline = false
    private(set) var loaded = false
    var failed = false
    private var generation = 0

    func select(_ value: AgentRoom?) {
        generation += 1
        room = value
        failed = false
        loaded = false
    }

    private func call(_ channel: (any ChatChannel)?, _ body: Fields) async throws -> Fields {
        guard let channel else { throw LinkError.offline }
        return try await channel.call("agent_group", body, "agent_group_resp")
    }

    func refresh(_ channel: (any ChatChannel)?) async {
        guard !busy else { return }
        let version = generation
        var query: Fields = ["action": "list"]
        if let room {
            query = ["action": "get", "group_id": room.id, "revision": String(loaded ? room.revision : 0)]
        }
        do {
            let response = try await call(channel, query)
            guard !Task.isCancelled, version == generation else { return }
            if let room {
                let next = AgentRoom(fields: response.object("group"))
                if next.id == room.id && next.revision >= room.revision {
                    self.room = next
                } else if !loaded { throw LinkError.invalid }
            } else {
                rooms = response.rows("groups").map { AgentRoom(fields: $0) }
            }
            available = response["available"] as? [String] ?? []
            loaded = true
            offline = false
        } catch {
            if !Task.isCancelled && version == generation { offline = true }
        }
    }

    func submit(_ channel: (any ChatChannel)?, _ command: Fields) async -> Bool {
        guard !busy else { return false }
        busy = true
        failed = false
        generation += 1
        defer { busy = false }
        do {
            let response = try await call(channel, command)
            if command.string("action") == "delete" {
                select(nil)
            } else {
                let next = AgentRoom(fields: response.object("group"))
                guard !next.id.isEmpty, room == nil || room?.id == next.id else { throw LinkError.invalid }
                room = next
                loaded = true
            }
            offline = false
            return true
        } catch {
            failed = true
            return false
        }
    }
}
