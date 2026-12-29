import Foundation

private extension String {
    var blank: Bool { allSatisfy(\.isWhitespace) }
}

struct HistoryPages {
    private(set) var entries: [RemoteEntry] = []
    private(set) var page = ""
    private var positions: [HistoryKey: Int] = [:]
    private var visited: Set<String> = []

    mutating func apply(_ reply: Fields, token: String) throws {
        guard token.isEmpty || token == page else { throw LinkError.invalid }
        let rows = reply.rows("entries")
        let next = reply.string("next_page_token")
        guard rows.count <= 200,
              next.isEmpty || (!rows.isEmpty && next != token && (token.isEmpty || !visited.contains(next))) else {
            if !token.isEmpty { page = "" }
            throw LinkError.invalid
        }
        if token.isEmpty { self = Self() }
        visited.insert(token)
        page = next
        for row in rows {
            let item = RemoteEntry(row, history: true)
            guard !item.tool.blank, !item.conversation.blank, !item.conversation.hasPrefix("_pending_") else { continue }
            if let index = positions[item.historyKey] {
                if (item.updated ?? .distantPast) > (entries[index].updated ?? .distantPast) { entries[index] = item }
            } else {
                positions[item.historyKey] = entries.count
                entries.append(item)
            }
        }
    }
}

@MainActor final class HistoryResumer {
    private var active: Set<HistoryKey> = []

    // 每个工作站共用一个实例。只有挂接明确返回 NOT_FOUND 才允许恢复。
    func resume(_ item: RemoteEntry, link: any ChatChannel, current: () -> Bool) async throws -> RemoteEntry? {
        guard item.relation != 1, !item.tool.blank, item.tool != "shell", !item.cwd.blank,
              !item.conversation.blank, !item.conversation.hasPrefix("_pending_") else { throw LinkError.invalid }
        guard active.insert(item.historyKey).inserted else { return nil }
        defer { active.remove(item.historyKey) }
        var request: Fields = ["tool": item.tool, "cwd": item.cwd, "resume_conversation_id": item.conversation,
                               "attach_existing": Fields()]
        let reply: Fields
        do {
            reply = try await link.call("start_session", request, "session_started")
        } catch AttachError.notFound {
            guard !Task.isCancelled, current() else { return nil }
            guard item.resumable else {
                throw LinkError.rejected(NSLocalizedString("工作站上的会话已经结束。", comment: ""))
            }
            request["attach_existing"] = nil
            request["native"] = Fields()
            reply = try await link.call("start_session", request, "session_started")
        }
        guard !Task.isCancelled, current() else { return nil }
        let row = reply.object("session")
        let conversation = row.object("conversation")
        guard row.flag("live"), !row.string("id").blank, row.string("tool") == item.tool,
              conversation.string("id") == item.conversation, conversation.string("provider") == item.tool else {
            throw LinkError.rejected(NSLocalizedString("工作站返回的会话与请求不符。", comment: ""))
        }
        return RemoteEntry(row)
    }
}

extension RemoteChat {
    /// 切换正式会话先读目标草稿。临时会话只向空目标移交，写入成功后再清临时记录。
    func bindDraft(to key: String, temporary: String? = nil, read: (String) throws -> MessageDraft,
                   save: @escaping (String, MessageDraft) throws -> Void) {
        flushDraft()
        saveDraft = nil
        do {
            let stored = try read(key)
            if temporary != nil && stored.text.isEmpty && !stored.hasContext {
                // 首条消息发送中，未确认的快照也要随正式会话编号绑定。
                saveDraft = { try save(key, $0) }
                let current = savedDraft
                if let temporary, !current.text.isEmpty || current.hasContext {
                    try save(key, current)
                    try save(temporary, MessageDraft())
                }
            } else {
                message = stored
                saveDraft = { try save(key, $0) }
            }
        } catch { storageError = error.localizedDescription }
    }
}
