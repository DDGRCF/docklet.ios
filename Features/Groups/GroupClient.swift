import Foundation
import Observation

struct GroupMessage: Identifiable {
    let fields: Fields
    var id: Int { fields.number("seq") }
    var kind: String { fields.string("kind") }
    var text: String { fields.string("text") }
    var author: String { fields.string("author") }
    var attachments: [GroupFile] { fields.rows("attachments").map { GroupFile(fields: $0) } }
    var mentions: [String] { fields["mentions"] as? [String] ?? [] }
}

struct GroupFile: Identifiable {
    let fields: Fields
    var id: String { fields.string("media_id") }
    var name: String { fields.string("filename") }
    var hash: Data { fields.bytes("sha256_plain") ?? Data() }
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
        let answered = invited.filter { tool in turn.contains { $0.author == tool && $0.kind == "answer" } }
        let speakers: [String]
        switch stage {
        case "answer": speakers = invited
        case "review": speakers = turn.first(where: { $0.kind == "answer" }).map { [$0.author] } ?? []
        case "summary": speakers = Array(answered.prefix(1))
        default: return []
        }
        return speakers.filter { tool in
            !turn.contains { $0.author == tool && ($0.kind == stage || (stage != "summary" && $0.kind == "error")) }
        }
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
    private(set) var attachmentsSupported = false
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
            attachmentsSupported = response.flag("attachments_supported")
            available = response["available"] as? [String] ?? []
            loaded = true
            offline = false
        } catch {
            if !Task.isCancelled && version == generation { offline = true }
        }
    }

    func submit(_ channel: (any ChatChannel)?, _ command: Fields,
                upload: (@MainActor (any ChatChannel) async throws -> [String])? = nil) async -> Bool {
        guard !busy else { return false }
        busy = true
        failed = false
        generation += 1
        defer { busy = false }
        do {
            var body = command
            if let upload {
                guard let channel, attachmentsSupported, command.string("action") == "send",
                      command.string("group_id") == room?.id else { throw LinkError.invalid }
                let request = command.string("request_id")
                let sent = room?.posts.first { !$0.fields.string("request_id").isEmpty &&
                    $0.kind == "question" && $0.fields.string("request_id") == request }
                let keys: [String]
                if let sent { keys = sent.attachments.map(\.id) }
                else { keys = try await upload(channel) }
                guard (1...6).contains(keys.count), Set(keys).count == keys.count,
                      keys.allSatisfy({ $0.hasPrefix("agf-") }) else { throw LinkError.invalid }
                body["attachment_ids"] = keys
            }
            try Task.checkCancellation()
            let response = try await call(channel, body)
            attachmentsSupported = response.flag("attachments_supported")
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
