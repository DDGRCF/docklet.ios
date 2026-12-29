import Foundation

struct SessionTask: Hashable, Identifiable {
    let id, state: String
    var active: Bool { ["starting", "running", "dispatched"].contains(state) }

    static func snapshot(_ rows: [Fields]) -> [SessionTask] {
        var seen = Set<String>()
        return rows.prefix(64).compactMap {
            let id = $0.string("id"), state = $0.string("state")
            let allowed = ["starting", "running", "dispatched", "completed", "failed", "stopped", "previous"]
            guard !id.isEmpty, id.utf8.count <= 512, allowed.contains(state), seen.insert(id).inserted else { return nil }
            return SessionTask(id: id, state: state)
        }
    }
}

struct RemoteEntry: Identifiable, Hashable {
    let sessionID, tool, cwd, title, preview, instance: String
    let tasks: [SessionTask]
    var isDesktop: Bool { sessionID.hasPrefix("desktop:") }
    var conversation: String
    let backend, relation, activity: Int
    let groupManaged: Bool
    let resumable: Bool
    let parent, liveID: String
    let updated: Date?
    let displayPreview: String
    var id: String { sessionID.isEmpty ? historyID(conversation) : "live/" + sessionID }
    private func historyID(_ id: String) -> String { "history/\(tool)/\(id)" }

    // A running instance can be reused by another conversation.
    func copyID(conversation: String) -> String {
        conversation.isEmpty ? id : historyID(conversation)
    }
    var terminal: Bool { backend == 1 || backend == 2 }
    var returnTool: String? {
        guard terminal, !isDesktop, !sessionID.isEmpty, !sessionID.hasPrefix("_resume_") else { return nil }
        if tool == "pi" { return "pi" }
        guard !conversation.isEmpty, !conversation.hasPrefix("_pending_") else { return nil }
        if tool == "agy" { return "antigravity" }
        return ["antigravity", "opencode", "devin", "grok", "claude", "omp"].contains(tool) ? tool : nil
    }

    func acceptsReturn(_ row: Fields) -> Bool {
        let result = RemoteEntry(row)
        guard let returnTool, row.flag("live"), result.tool == returnTool, result.backend == 3,
              !result.sessionID.isEmpty, result.sessionID != sessionID, !result.conversation.isEmpty else { return false }
        return returnTool == "pi" || result.conversation == conversation
    }

    var folder: String? {
        let path = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? NSLocalizedString("根目录", comment: "")
    }

    var label: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        if sessionID.isEmpty && !conversation.isEmpty { return conversation }
        return folder ?? (sessionID.isEmpty ? NSLocalizedString("未命名会话", comment: "") : sessionID)
    }

    // The server may truncate a Markdown destination mid-URL. Keep the original for search.
    private static func cleanPreview(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        return String(text.prefix(600))
            .replacingOccurrences(of: #"!?\[([^\]\n]*)\]\((?:[^()\n]++|\((?:[^()\n]++|\([^()\n]*+\))*+\))*+\)?"#,
                                  with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?:https?://|file:/|content://|(?<!\S)(?:~?/|[A-Za-z]:\\))[^\s，。；！？、]+"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([，。；！？、])"#, with: "$1", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    init(_ row: Fields, history: Bool = false) {
        groupManaged = row.flag("group_managed")
        instance = row.string("instance_id")
        tasks = history ? [] : SessionTask.snapshot(row.rows("tasks"))
        liveID = history ? row.string("session_id") : row.string("id")
        sessionID = history ? "" : liveID
        conversation = row.object("conversation").string("id")
        resumable = row.object("conversation").flag("resumable")
        tool = row.string("tool")
        cwd = row.string("cwd")
        title = row.string("title")
        preview = row.string(history ? "preview" : "last_reply_preview")
        displayPreview = Self.cleanPreview(preview)
        let milliseconds = row.number(history ? "updated_unix_ms" : "last_activity_unix_ms")
        updated = milliseconds > 0 ? Date(timeIntervalSince1970: Double(milliseconds) / 1000) : nil
        backend = row.number("backend")
        relation = row.number("relation")
        activity = row.number("activity")
        parent = row.string("parent_id").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
