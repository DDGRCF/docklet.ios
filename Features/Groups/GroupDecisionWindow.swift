import Foundation

/// 仅使用公开的结构化群消息。请求号和消息序号只用于归属检查，不传入模型。
struct GroupDecisionWindow {
    struct Turn: Equatable {
        let role, agent, text: String
        let audience: [String]
    }

    private var roomID = ""
    private var members: [String] = []
    private var request = ""
    private var topic = 0
    private var cursor = 0
    private var histories: [String: [Turn]] = [:]
    private(set) var listeners: Set<String> = []
    private(set) var discarded = false

    // 只有本页 send 的成功回执能创建窗口。断线补读和幂等重试均不认领过去的问题。
    mutating func accept(previous: AgentRoom, current: AgentRoom, request: String,
                         open: Bool, configured: Set<String>) -> Bool {
        guard previous.id == current.id, previous.members == current.members,
              request != self.request, !request.isEmpty, previous.acknowledged(request) == nil,
              current.stage != "stopped", current.stage != "interrupted",
              let question = current.posts.last(where: { $0.kind == "question" }),
              question.request == request, question.author == "human",
              question.fields.number("topic_seq") == question.id,
              question.id > (previous.posts.last?.id ?? 0),
              Set(question.mentions).isSubset(of: current.members) else { return false }
        if current.id != roomID || current.members != members { self = Self() }
        guard question.id > cursor else { return false }
        roomID = current.id
        members = current.members
        self.request = request
        topic = question.id
        cursor = topic - 1
        let recipients = open || question.mentions.isEmpty ? members : question.mentions
        listeners = configured.intersection(recipients)
        return true
    }

    mutating func observe(_ room: AgentRoom, configured: Set<String>) -> [String: [Turn]] {
        discarded = false
        guard !request.isEmpty else { return [:] }
        guard room.id == roomID, room.members == members, room.stage != "stopped", room.stage != "interrupted" else {
            self = Self()
            return [:]
        }
        listeners.formIntersection(configured)
        histories = histories.filter { configured.contains($0.key) }
        var changed = false
        for post in room.posts where post.id > cursor {
            cursor = post.id
            if post.kind == "question" && (post.request != request || post.id != topic) {
                self = Self()
                return [:]
            }
            guard post.request == request, post.topic == topic else { continue }
            let question = post.kind == "question"
            var body = post.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !question {
                guard members.contains(post.author), ["answer", "review", "summary"].contains(post.kind) else { continue }
                if body.prefixMatch(of: #/\{[ \t]*"group_self"[ \t]*:/#) != nil {
                    guard let newline = body.firstIndex(of: "\n") else { continue }
                    body = body[newline...].trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !body.isEmpty, body != "NO_REPLY", body != "NO_REPLY_END" else { continue }
            }
            guard !body.isEmpty, body.utf16.count <= 4096, !body.contains(".docklet/attachments/") else {
                discarded = true
                for tool in listeners { histories[tool] = nil }
                changed = false
                continue
            }
            for tool in listeners {
                let turn = Turn(role: question ? "user" : post.author == tool ? "assistant" : "peer",
                                agent: question ? "user" : post.author, text: body,
                                audience: question ? post.mentions : [])
                histories[tool] = Array((histories[tool] ?? []).suffix(7)) + [turn]
            }
            changed = true
        }
        return changed ? histories.filter { listeners.contains($0.key) } : [:]
    }
}

extension GroupSession {
    var awaitingUser: Bool { state == "approval" || state == "input" }

    // 群里正在派发时，普通会话的空闲快照可能还没更新。
    var speakingPhase: String {
        if state == "approval" { return "approval" }
        if state == "input" { return "question" }
        return "working"
    }
}
