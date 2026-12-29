import Foundation
import Observation

struct GroupMessage: Identifiable {
    let fields: Fields
    var id: Int { fields.number("seq") }
    var kind: String { fields.string("kind") }
    var text: String { fields.string("text") }
    var author: String { fields.string("author") }
    var topic: Int { kind == "question" ? id : fields.number("topic_seq") }
    var continues: Int { fields.number("continues_topic") }
    var request: String { fields.string("request_id") }
    var attachments: [GroupFile] { fields.rows("attachments").map { GroupFile(fields: $0) } }
    var mentions: [String] { fields["mentions"] as? [String] ?? [] }
    var names: [String: String] {
        fields.rows("display_names").reduce(into: [:]) { $0[$1.string("tool")] = $1.string("name") }
    }
}

struct GroupQuote: Identifiable {
    let id: Int
    let author, text: String

    /// 摘录只拼入正文，点名从用户实际编辑的文本单独解析。
    func quoting(_ body: String) -> String {
        let excerpt = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .joined(separator: "\n> ")
        let prefix = "> [\(author)] \(excerpt)"
        return body.isEmpty ? prefix : prefix + "\n\n" + body
    }
}

struct GroupFile: Identifiable {
    let fields: Fields
    var id: String { fields.string("media_id") }
    var name: String { fields.string("filename") }
    var hash: Data { fields.bytes("sha256_plain") ?? Data() }
}

struct GroupSession: Identifiable, Equatable {
    let id, tool, conversation, title, cwd, model, state: String
    let models: [String]

    init?(_ row: Fields) {
        id = row.string("session_id")
        tool = row.string("tool")
        conversation = row.string("conversation_id")
        title = row.string("title")
        cwd = row.string("cwd")
        model = row.string("model")
        state = row.string("state")
        models = row["models"] as? [String] ?? []
        guard !id.isEmpty, !tool.isEmpty, !conversation.isEmpty, !conversation.hasPrefix("_pending_") else { return nil }
    }

    func isPresent(in sessions: [GroupSession]) -> Bool {
        sessions.contains { $0.id == id && $0.tool == tool && $0.conversation == conversation }
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || [title, tool, cwd].contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

struct GroupProfile: Equatable {
    let tool: String
    var name, role, model, sessionID, conversation: String
    var automatic: Bool

    init(_ tool: String, fields: Fields = [:]) {
        self.tool = tool
        name = fields.string("name")
        role = fields.string("role")
        model = fields.string("model")
        sessionID = fields.string("session_id")
        conversation = fields.string("conversation_id")
        automatic = fields.flag("automatic")
    }

    var fields: Fields {
        ["tool": tool, "name": name, "role": role, "model": model,
         "session_id": sessionID, "conversation_id": conversation, "automatic": automatic]
    }

    var bound: Bool { !sessionID.isEmpty && !conversation.isEmpty && !conversation.hasPrefix("_pending_") }

    func matches(_ session: GroupSession) -> Bool {
        bound && session.tool == tool && session.id == sessionID && session.conversation == conversation
    }

    mutating func bind(_ session: GroupSession?) {
        guard session == nil || session?.tool == tool else { return }
        if let session {
            if matches(session) { return }
            model = ""
        }
        sessionID = session?.id ?? ""
        conversation = session?.conversation ?? ""
        automatic = false
    }

    var valid: Bool {
        let lower = name.lowercased()
        return name.utf8.count <= 48 && name.wholeMatch(of: #/[\p{L}\p{N}_-]*/#) != nil &&
            (lower == tool || !["human", "codex", "claude", "pi"].contains(lower)) &&
            role.utf8.count <= 512 && role.rangeOfCharacter(from: .controlCharacters) == nil &&
            (model.isEmpty || model.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9_./:-]{0,127}/#) != nil)
    }
}

struct GroupSettings: Equatable {
    var name: String
    var members: [String]
    var profiles: [String: GroupProfile]

    init(_ room: AgentRoom?) {
        name = room?.name ?? ""
        members = room?.members ?? []
        profiles = room?.profiles ?? [:]
    }

    func profile(_ tool: String) -> GroupProfile { profiles[tool] ?? GroupProfile(tool) }

    mutating func invite(_ session: GroupSession) {
        let tool = session.tool
        if !members.contains(tool) { members.append(tool) }
        profiles[tool, default: GroupProfile(tool)].bind(session)
    }

    var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool {
        let selected = members.map { profile($0) }
        let names = selected.map { $0.name.lowercased() }.filter { !$0.isEmpty }
        return (1...120).contains(cleanName.utf8.count) && cleanName.rangeOfCharacter(from: .controlCharacters) == nil &&
            (2...3).contains(members.count) && Set(members).count == members.count &&
            selected.allSatisfy(\.valid) && names.count == Set(names).count
    }

    func command(room: AgentRoom?, request: String) -> Fields {
        var body: Fields = ["action": room == nil ? "create" : "edit", "name": cleanName,
                            "group_id": room?.id ?? "", "revision": String(room?.revision ?? 0),
                            "request_id": request, "members": members]
        body["profiles"] = members.map { profile($0).fields }
        return body
    }
}

/// 发送、输入候选与历史链接共用解析规则，重名时仅接受原工具名。
struct GroupMentions {
    let names: [String: String]
    private let aliases: [String: String]

    init(_ names: [String: String]) {
        self.names = names
        var unique: [String: String] = [:]
        for (tool, name) in names {
            let key = name.lowercased()
            guard !key.isEmpty, names[key] == nil,
                  names.values.filter({ $0.lowercased() == key }).count == 1 else { continue }
            unique[key] = tool
        }
        aliases = unique
    }

    func tag(_ tool: String) -> String {
        guard let name = names[tool], aliases[name.lowercased()] == tool else { return "@" + tool.capitalized }
        return "@" + name
    }

    private func asciiWord(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || "_-".contains(c))
    }

    /// 引用、代码、邮箱和路径里的 @ 只属于正文，不改变收件人。
    private func ignoredRanges(_ text: String) -> [Range<String.Index>] {
        text.matches(of: #/~~~[\s\S]*?(?:~~~|$)|\x60{3}[\s\S]*?(?:\x60{3}|$)|\x60[^\x60\n]*\x60|(?:^|\n)[ \t]*>[^\n]*|[A-Za-z0-9_.%+-]+@[A-Za-z0-9.-]+\.[A-Za-z0-9-]+|[@＠][^\s@＠]*[\/.][^\s@＠]*/#).map(\.range)
    }

    func ranges(_ text: String) -> [(range: Range<String.Index>, tool: String)] {
        var marks: [(Range<String.Index>, String)] = []
        var previous = text.startIndex
        var ignored = ignoredRanges(text)[...]
        for match in text.matches(of: #/[@＠]([a-zA-Z0-9_-]*)/#) {
            let start = match.range.lowerBound
            if start < previous { continue }
            while let first = ignored.first, first.upperBound <= start { ignored = ignored.dropFirst() }
            if ignored.first?.contains(start) == true { continue }
            let tail = text[match.1.startIndex...]
            var end = match.range.upperBound
            var tool = match.1.lowercased()
            for (alias, member) in aliases {
                guard let range = tail.range(of: alias, options: [.anchored, .caseInsensitive]),
                      range.upperBound >= end,
                      range.upperBound == text.endIndex || !asciiWord(text[range.upperBound]) else { continue }
                end = range.upperBound
                tool = member
            }
            marks.append((start..<end, tool))
            previous = end
        }
        return marks
    }

    func query(in text: String, cursor: String.Index) -> Range<String.Index>? {
        guard let start = text[..<cursor].suffix(128).lastIndex(where: { $0 == "@" || $0 == "＠" }),
              cursor == text.endIndex || !asciiWord(text[cursor]) else { return nil }
        if start != text.startIndex, text[start] == "@" {
            let before = text[text.index(before: start)]
            if asciiWord(before) || "%+".contains(before) { return nil }
        }
        let word = text[text.index(after: start)..<cursor].lowercased()
        guard word.allSatisfy({ $0.isLetter || $0.isNumber || "_-./".contains($0) }),
              names[word] == nil, aliases[word] == nil else { return nil }
        return start..<cursor
    }
}

struct AgentRoom: Identifiable {
    let fields: Fields
    var id: String { fields.string("id") }
    var name: String { fields.string("name") }
    var members: [String] { fields["members"] as? [String] ?? [] }
    var revision: Int { fields.number("revision") }
    var stage: String { fields.string("stage") }
    var run: String { fields.string("run_id") }
    var updated: Int { fields.number("updated_unix_ms") }
    var posts: [GroupMessage] { fields.rows("posts").map { GroupMessage(fields: $0) } }
    var profiles: [String: GroupProfile] {
        fields.rows("profiles").reduce(into: [:]) { result, row in
            let tool = row.string("tool")
            if members.contains(tool) { result[tool] = GroupProfile(tool, fields: row) }
        }
    }

    func avatarKey(_ tool: String) -> String { "\(id)/\(tool)" }

    var typing: [String] {
        guard !run.isEmpty, let speakers = fields["speakers"] as? [String] else { return [] }
        return members.filter { speakers.contains($0) }
    }

    func targets(_ text: String, names: [String: String] = [:]) -> [String]? {
        let result = Set(GroupMentions(names).ranges(text).map(\.tool))
        guard result.isSubset(of: members) else { return nil }
        return members.filter { result.contains($0) }
    }

    func fileSource(_ sessions: [GroupSession]) -> GroupSession? {
        let profiles = self.profiles
        let sources = sessions.filter { !$0.cwd.isEmpty }
        for tool in members {
            if let profile = profiles[tool], let match = sources.first(where: profile.matches) { return match }
        }
        return sources.first
    }

    func externalSessions(_ sessions: [GroupSession]) -> [GroupSession] {
        let linked = Set(profiles.values.map(\.sessionID))
        return sessions.filter { !linked.contains($0.id) }
    }

    /// 分工只按原始快照提交，不覆盖并发更新的昵称、绑定或其他成员的职责。
    func rolesCommand(_ edits: [String: String]) -> Fields? {
        guard Set(edits.keys).isSubset(of: members) else { return nil }
        var changes: [Fields] = []
        for tool in members {
            guard let value = edits[tool] else { continue }
            let role = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard role.utf8.count <= 512, role.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            let previous = profiles[tool]?.role ?? ""
            if previous != role { changes.append(["tool": tool, "previous_role": previous, "role": role]) }
        }
        guard !changes.isEmpty else { return nil }
        return ["action": "roles", "group_id": id, "revision": String(revision),
                "continue_run_id": run, "role_changes": changes]
    }

    func acknowledged(_ request: String) -> GroupMessage? {
        guard !request.isEmpty else { return nil }
        return posts.first { $0.kind == "question" && $0.request == request }
    }
}

// 只依赖已配对通道，群内请求不进入普通会话的输入或时间线。
@MainActor @Observable
final class GroupClient {
    private(set) var rooms: [AgentRoom] = []
    private(set) var room: AgentRoom?
    private(set) var available: [String] = []
    private(set) var sessions: [GroupSession] = []
    private(set) var busy = false
    private(set) var uploading = false
    private(set) var offline = false
    private(set) var loaded = false
    private(set) var invalidateReceipts = false
    var failed = false
    private var generation = 0

    func select(_ value: AgentRoom?) {
        generation += 1
        room = value
        failed = false
        loaded = false
    }

    private func updateDirectory(_ response: Fields) {
        available = response["available"] as? [String] ?? []
        sessions = response.rows("sessions").compactMap(GroupSession.init)
    }

    func sendCommand(_ room: AgentRoom, request: String, text: String, targets: [String],
                     discuss: Bool, names: [String: String], references: [GroupSession] = []) -> Fields? {
        guard text.utf8.count <= 8192, Set(targets).isSubset(of: room.members),
              references.count <= 3, Set(references.map(\.id)).count == references.count,
              references.allSatisfy({ $0.isPresent(in: room.externalSessions(sessions)) }) else { return nil }
        let roster: [Fields] = room.members.compactMap { tool in
            guard let name = names[tool]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name.utf8.count <= 96, name.lowercased() != tool,
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return ["tool": tool, "name": name]
        }
        var body: Fields = ["action": "send", "group_id": room.id, "revision": String(room.revision),
                            "request_id": request, "text": text, "mentions": targets, "brief": !discuss,
                            "display_names": roster, "allow_listeners": discuss]
        if !room.run.isEmpty { body["continue_run_id"] = room.run }
        if !references.isEmpty { body["reference_session_ids"] = references.map(\.id) }
        return body
    }

    private func call(_ channel: (any ChatChannel)?, _ body: Fields) async throws -> Fields {
        guard let channel else { throw LinkError.offline }
        return try await channel.call("agent_group", body, "agent_group_resp")
    }

    // 不复用增量轮询缓存，按工具、实例和正式对话三者同时匹配。
    func resolve(_ channel: any ChatChannel, tool: String) async throws -> GroupSession? {
        guard let target = room, !busy else { return nil }
        let version = generation
        let response = try await call(channel, ["action": "get", "group_id": target.id])
        let current = AgentRoom(fields: response.object("group"))
        guard !Task.isCancelled, version == generation, current.id == target.id,
              current.revision >= (room?.revision ?? target.revision),
              let profile = current.profiles[tool] else { return nil }
        room = current
        updateDirectory(response)
        return sessions.first(where: profile.matches)
    }

    func refresh(_ channel: (any ChatChannel)?, deleted: (AgentRoom) -> Void = { _ in }) async {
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
                } else if !loaded || !next.id.isEmpty { throw LinkError.invalid }
            } else {
                rooms = response.rows("groups").map { AgentRoom(fields: $0) }.sorted { $0.updated > $1.updated }
            }
            updateDirectory(response)
            loaded = true
            offline = false
        } catch {
            guard !Task.isCancelled, version == generation else { return }
            if let error = error as? GroupRequestError, error.code == 2, let room {
                deleted(room)
                select(nil)
                offline = false
            } else { offline = true }
        }
    }

    func submit(_ channel: (any ChatChannel)?, _ command: Fields,
                upload: (@MainActor (any ChatChannel) async throws -> [String])? = nil) async -> Bool {
        guard !busy else { return false }
        busy = true
        invalidateReceipts = false
        failed = false
        generation += 1
        let version = generation
        defer { busy = false; uploading = false }
        do {
            var body = command
            if let upload {
                guard let channel, command.string("action") == "send",
                      command.string("group_id") == room?.id else { throw LinkError.invalid }
                let sent = room?.acknowledged(command.string("request_id"))
                let keys: [String]
                if let sent { keys = sent.attachments.map(\.id) }
                else {
                    uploading = true
                    keys = try await upload(channel)
                    uploading = false
                }
                guard (1...6).contains(keys.count), Set(keys).count == keys.count,
                      keys.allSatisfy({ $0.hasPrefix("agf-") }) else { throw LinkError.invalid }
                body["attachment_ids"] = keys
            }
            try Task.checkCancellation()
            guard version == generation else { return false }
            let response = try await call(channel, body)
            guard version == generation else { return false }
            if command.string("action") == "delete" {
                select(nil)
            } else {
                let next = AgentRoom(fields: response.object("group"))
                guard !next.id.isEmpty, room == nil || room?.id == next.id,
                      next.revision >= (room?.revision ?? 0) else { throw LinkError.invalid }
                room = next
                loaded = true
            }
            updateDirectory(response)
            offline = false
            return true
        } catch {
            if !Task.isCancelled && version == generation {
                failed = true
                // Bridge 重启可能清理未提交的回执。版本冲突和断连均保留仍可用的回执。
                invalidateReceipts = (error as? GroupRequestError)?.code == 1 && upload != nil
            }
            return false
        }
    }
}
