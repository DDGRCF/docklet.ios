import Foundation

/// 只为普通会话的展示提取群任务，保留原始消息用于同步、搜索和编辑。
struct GroupTaskPrompt {
    struct Reply {
        let author, text: String
    }

    enum Lookup { case found, empty, failed }
    let lookup: Lookup?
    let member, role, question: String
    let files, missing: [String]
    let review, pending: Bool
    let replies: [Reply]
    private(set) var roles: [Reply] = []
    private let canDeclare, canStaySilent: Bool

    var lookupTitle: String? {
        switch lookup {
        case .found: String(format: NSLocalizedString("查阅了 %1$@ 条群消息", comment: ""), String(replies.count))
        case .empty: NSLocalizedString("未找到相关群消息", comment: "")
        case .failed: NSLocalizedString("未能读取群消息", comment: "")
        case nil: nil
        }
    }

    var summary: String {
        if let lookupTitle, replies.isEmpty { return lookupTitle }
        let body = ([question] + files).filter { !$0.isEmpty }
        let peers = (roles + replies).map { $0.author + " · " + $0.text }
        return (body + peers + missing).joined(separator: "\n")
    }

    private static func object(_ line: Substring) -> Fields? {
        try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Fields
    }

    init?(text: String) {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let update = raw.hasPrefix("接续本轮群聊。")
        guard raw.utf8.count <= 256 * 1024, update || raw.hasPrefix("你在自己的工作会话中参与群聊。"),
              let start = raw.range(of: "\n{"), raw[..<start.lowerBound].utf8.count <= 8192 else { return nil }
        let intro = raw[..<start.lowerBound]
        let lines = raw[raw.index(after: start.lowerBound)...].split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard let line = lines.first, let payload = Self.object(line) else { return nil }
        if intro.hasPrefix("接续本轮群聊。以下是你查的旧群消息，") {
            guard lines.count == 1, payload.count == 1, let result = payload["group_history_result"] as? Fields,
                  let items = Self.lookupReplies(result) else { return nil }
            member = ""
            role = ""
            question = ""
            files = []
            missing = []
            review = true
            pending = false
            canDeclare = false
            canStaySilent = true
            replies = items
            lookup = result["error"] != nil ? .failed : (items.isEmpty ? .empty : .found)
            return
        }
        lookup = nil
        let me = payload.string("self")
        let tools = ["pi", "codex", "claude"]
        guard tools.contains(me) else { return nil }
        if payload["group_roles"] != nil {
            guard intro.hasPrefix("接续本轮群聊。用户调整了群内分工。"), intro.contains("NO_REPLY"), lines.count == 1,
                  let changes = payload["group_roles"] as? [String: String],
                  (2...3).contains(changes.count), changes[me] != nil, Set(changes.keys).isSubset(of: tools),
                  changes.values.allSatisfy({ $0.utf8.count <= 512 && $0.rangeOfCharacter(from: .controlCharacters) == nil })
            else { return nil }
            let names = payload.object("names")
            roles = tools.compactMap { tool in
                guard let role = changes[tool] else { return nil }
                let author = names.string(tool)
                return Reply(author: author.isEmpty ? tool.capitalized : author, text: role.isEmpty ? "—" : role)
            }
            if payload.count == 2 {
                member = me.capitalized
                role = ""
                question = ""
                files = []
                missing = []
                review = true
                pending = false
                canDeclare = false
                canStaySilent = true
                replies = []
                return
            }
        }
        guard let history = payload["public_history"] as? [Fields] else { return nil }
        let stage = payload.string("stage")
        review = stage == "review"
        canDeclare = !update && intro.contains("group_self")
        canStaySilent = review || intro.contains("NO_REPLY")
        let absent = payload["missing_responses"] as? [String] ?? []
        if update {
            let allowed: Set<String> = ["self", "stage", "turn", "topic", "names", "public_history", "group_roles",
                                        "missing_responses", "older_messages_omitted", "awaiting_delivery"]
            guard lines.count == 1, intro.contains("NO_REPLY"), review, allowed.isSuperset(of: payload.keys),
                  payload.string("turn").wholeMatch(of: #/[A-Za-z0-9_-]{12,64}/#) != nil,
                  let topic = payload["topic"] as? Int, topic > 0,
                  absent.allSatisfy({ $0 != me && tools.contains($0) }) else { return nil }
            let names = payload.object("names")
            func display(_ tool: String) -> String {
                names.string(tool).isEmpty ? tool.capitalized : names.string(tool)
            }
            var rows: [Reply] = []
            var last = topic
            for post in history {
                let author = post.string("author")
                guard author != me, tools.contains(author), let seq = post["seq"] as? Int, seq > last,
                      post["topic"] as? Int == topic, ["answer", "review"].contains(post.string("kind")),
                      !post.string("text").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                rows.append(Reply(author: display(author), text: post.string("text")))
                last = seq
            }
            pending = payload.flag("awaiting_delivery")
            guard pending == (rows.isEmpty && absent.isEmpty && roles.isEmpty) else { return nil }
            member = display(me)
            role = ""
            question = ""
            files = []
            missing = absent.map(display)
            replies = rows
            return
        }

        guard intro.contains("human_question"), intro.contains("public_history"), intro.contains("member_profiles"),
              lines.count <= 2, stage == "answer" || review,
              let members = payload["members"] as? [String], (2...3).contains(members.count),
              Set(members).count == members.count, members.contains(me), Set(members).isSubset(of: tools),
              let profiles = payload["member_profiles"] as? [Fields] else { return nil }
        if lines.count == 2 {
            guard let inputs = Self.object(lines[1]), inputs.count == 1, inputs["attachment_inputs"] is [Any] else { return nil }
        }
        let human = payload.object("human_question")
        guard let seq = human["seq"] as? Int, seq > 0, human["topic"] as? Int == seq,
              human.string("author") == "human", human.string("kind") == "question",
              let body = human["text"] as? String, let attachments = human["attachments"] as? [Fields] else { return nil }
        let filenames = attachments.map { $0.string("name") }
        guard filenames.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !filenames.isEmpty else { return nil }
        func profile(_ tool: String) -> Fields {
            profiles.first { $0.string("member") == tool } ?? [:]
        }
        func display(_ tool: String) -> String {
            let name = profile(tool).string("name")
            return name.isEmpty ? tool.capitalized : name
        }
        member = display(me)
        role = profile(me).string("role")
        question = body
        files = filenames
        pending = false
        missing = absent.filter { $0 != me && members.contains($0) }.map(display)
        let rows: [Reply] = history.compactMap { row in
            let author = row.string("author")
            guard members.contains(author), author != me, row["topic"] as? Int == seq,
                  ["answer", "review"].contains(row.string("kind")), !row.string("text").isEmpty else { return nil }
            return Reply(author: display(author), text: row.string("text"))
        }
        replies = review ? Array(rows.suffix(4)) : []
    }

    private static func lookupReplies(_ result: Fields) -> [Reply]? {
        let rows: [Fields]
        if result.count == 1, let row = result["message"] as? Fields {
            rows = [row]
        } else if result.count == 1, result["error"] is String {
            return []
        } else {
            guard Set(result.keys).isSubset(of: ["messages", "next_before"]),
                  let list = result["messages"] as? [Fields], list.count <= 8 else { return nil }
            rows = list
        }
        var output: [Reply] = []
        for row in rows {
            guard let seq = row["seq"] as? Int, let topic = row["topic"] as? Int, topic > 0, topic <= seq,
                  let text = row["text"] as? String else { return nil }
            let author = row.string("author")
            switch row.string("kind") {
            case "question": guard author == "human" else { return nil }
            case "answer", "review", "summary":
                guard ["pi", "codex", "claude", "summary"].contains(author) else { return nil }
            default: return nil
            }
            let name = author == "human" ? "#\(seq)" : "#\(seq) · \(author.capitalized)"
            output.append(Reply(author: name, text: text))
        }
        return output
    }

    static func isLookupCommand(_ raw: String) -> Bool {
        guard raw.utf8.count <= 4096, raw.contains("\"group_history\"") else { return false }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```") {
            text = text.dropFirst(text.hasPrefix("```json") ? 7 : 3).dropLast(3).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let request = object(text[...]), request.count == 1 else { return false }
        return request["group_history"] is Fields
    }

    func publicReply(_ raw: String) -> String {
        if Self.isLookupCommand(raw) { return "" }
        if canStaySilent && raw == "NO_REPLY" { return "" }
        guard canDeclare, raw.hasPrefix("{"),
              let first = raw.split(separator: "\n", maxSplits: 1).first, first.utf8.count <= 4096,
              first.prefixMatch(of: #/\{\s*"group_self"\s*:/#) != nil else { return raw }
        let body = raw[first.endIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { return canStaySilent && body == "NO_REPLY" ? "" : body }
        guard let header = Self.object(first), header.count == 1,
              let update = header["group_self"] as? [String: String], !update.isEmpty,
              update.allSatisfy({ ["name", "role"].contains($0.key) && !$0.value.isEmpty && question.contains($0.value) })
        else { return raw }
        return ["name", "role"].compactMap { update[$0] }.joined(separator: " · ")
    }
}
