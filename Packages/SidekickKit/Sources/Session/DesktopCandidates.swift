import Foundation

/// 凭据只在打开的选择器内使用。不持久化，也不转移到下一条连接。
struct DesktopOffer: Identifiable, Hashable {
    enum Mode: String { case attach, wait, resume, view }
    let id: String
    let entry: RemoteEntry
    let mode: Mode

    init?(_ fields: Fields) {
        id = fields.string("token")
        entry = RemoteEntry(fields.object("entry"), history: true)
        guard !id.isEmpty, !entry.tool.isEmpty, let mode = Mode(rawValue: fields.string("mode")) else { return nil }
        self.mode = mode
    }

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || [entry.tool, entry.title, entry.cwd].contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

@MainActor
struct DesktopCandidates {
    let link: any ChatChannel

    func scan() async throws -> [DesktopOffer] {
        let response = try await link.call("desktop_sessions", ["action": "scan"], "desktop_sessions_resp")
        var seen = Set<String>()
        return response.rows("candidates").compactMap(DesktopOffer.init).filter { seen.insert($0.id).inserted }
    }

    enum Result {
        case changed(DesktopOffer)
        case opened(RemoteEntry)
    }

    func request(_ offer: DesktopOffer, claim: Bool) async throws -> Result {
        guard claim ? [.attach, .resume].contains(offer.mode) : offer.mode == .wait else { throw LinkError.invalid }
        let response = try await link.call("desktop_sessions",
            ["action": claim ? "claim" : "status", "token": offer.id], "desktop_sessions_resp")
        try Task.checkCancellation()
        if let session = response["session"] as? Fields {
            let next = RemoteEntry(session)
            guard claim, session.flag("live"), !next.sessionID.isEmpty, next.tool == offer.entry.tool,
                  next.cwd == offer.entry.cwd, next.conversation == offer.entry.conversation,
                  offer.mode == .attach ? (next.isDesktop && next.terminal) : (!next.isDesktop && next.backend == 3)
            else { throw LinkError.invalid }
            return .opened(next)
        }
        let rows = response.rows("candidates")
        guard rows.count == 1, let next = DesktopOffer(rows[0]), next.id == offer.id,
              next.entry.tool == offer.entry.tool, next.entry.cwd == offer.entry.cwd,
              next.entry.conversation == offer.entry.conversation else { throw LinkError.invalid }
        return .changed(next)
    }
}

/// 仅保留用户和助手发言。分页游标也要计算被过滤掉的工具行。
struct DesktopTranscript {
    struct Line: Identifiable {
        let id: Int
        let user: Bool
        let text: String
    }

    private(set) var lines = [Line]()
    private(set) var more = false
    private var cursor = 0
    private var anchor = ""

    func request(for entry: RemoteEntry) throws -> Fields {
        guard !entry.conversation.isEmpty else { throw LinkError.invalid }
        var body: Fields = ["tool": entry.tool, "conversation_id": entry.conversation, "limit": 100, "before_seq": String(cursor)]
        if cursor > 0 { body["anchor"] = ["seq": String(cursor), "message_id": anchor] }
        return body
    }

    mutating func apply(_ page: Fields, conversation: String) throws {
        let rows = page.rows("messages")
        guard !conversation.isEmpty, rows.allSatisfy({ $0.string("conversation_id") == conversation })
        else { throw LinkError.invalid }
        if page.number("reset_reason") != 0 { self = Self() }
        var ids = Set(lines.map(\.id))
        for row in rows {
            let seq = row.number("seq"), role = row.number("role")
            guard seq > 0, ids.insert(seq).inserted, role == 1 || role == 2 else { continue }
            let text = row.rows("parts").compactMap { ($0["text"] as? Fields)?.string("text") }.joined(separator: "\n")
            if !text.isEmpty { lines.append(Line(id: seq, user: role == 1, text: text)) }
        }
        lines.sort { $0.id < $1.id }
        more = false
        if let first = rows.min(by: { $0.number("seq") < $1.number("seq") }),
           first.number("seq") > 0, cursor == 0 || first.number("seq") < cursor, !first.string("id").isEmpty {
            cursor = first.number("seq")
            anchor = first.string("id")
            more = page.flag("has_more")
        }
    }
}
