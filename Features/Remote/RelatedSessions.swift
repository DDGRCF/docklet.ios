import SwiftUI

struct RelatedSessions: View {
    let chat: RemoteChat
    let space: RemoteWorkspace
    @State private var entries: [RemoteEntry] = []
    @State private var page = ""
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        let key = HistoryKey(tool: chat.entry.tool, conversation: chat.conversation)
        let connections = HistoryConnections(current: key, source: chat.entry.sourceKey,
                                             entries: entries + space.history)
        Section {
            if let parent = connections.parent { row(parent, role: NSLocalizedString("上级会话", comment: "")) }
            ForEach(connections.branches) { row($0, role: NSLocalizedString("分支", comment: "")) }
            ForEach(chat.tasks) { task in
                if let child = connections.subtasks.first(where: { $0.conversation == task.id }) {
                    row(child, role: task.status)
                } else {
                    HStack {
                        if task.active { ProgressView().controlSize(.small) }
                        Text(verbatim: task.status).font(.callout)
                        Spacer()
                        Text(verbatim: task.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            ForEach(connections.subtasks.filter { child in !chat.tasks.contains { $0.id == child.conversation } }) {
                row($0, role: NSLocalizedString("子任务 · 只读", comment: ""))
            }
            if let failure {
                Text(verbatim: failure).foregroundStyle(.secondary)
            } else if connections.isEmpty && chat.tasks.isEmpty && !loading {
                Text("已加载的历史中没有关联会话。").foregroundStyle(.secondary)
            }
            if loading { ProgressView() }
            else if failure != nil || !page.isEmpty {
                Button(failure == nil ? NSLocalizedString("继续查找", comment: "") : NSLocalizedString("重新查找", comment: "")) { Task { await load() } }
            }
        }
        .task { await load() }
    }

    private func row(_ entry: RemoteEntry, role: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: role).font(.caption).foregroundStyle(.secondary).padding(.leading, 10)
            SessionEntryRow(entry: entry, title: space.displayTitle(entry),
                            avatar: space.avatars.getOrNull(space.avatarKey(entry), tool: entry.tool), open: {
                chat.panel = nil
                space.select(entry)
            })
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 2, trailing: 4))
    }

    private func load() async {
        guard !loading else { return }
        let conversation = chat.conversation
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let result = try await chat.link.call("list_history", [
                "tool": chat.entry.tool, "limit": 100, "page_token": page
            ], "history")
            guard !Task.isCancelled, space.chat === chat, chat.conversation == conversation else { return }
            var seen = Set(entries.map(\.historyKey))
            for row in result.rows("entries") {
                let entry = RemoteEntry(row, history: true)
                guard entry.tool == chat.entry.tool, !entry.conversation.isEmpty,
                      seen.insert(entry.historyKey).inserted else { continue }
                entries.append(entry)
            }
            let next = result.string("next_page_token")
            page = next == page ? "" : next
        } catch {
            if !Task.isCancelled && chat.conversation == conversation { failure = error.localizedDescription }
        }
    }
}


private extension SessionTask {
    var status: String {
        switch state {
        case "starting": NSLocalizedString("正在启动", comment: "")
        case "running": NSLocalizedString("正在处理", comment: "")
        case "dispatched": NSLocalizedString("已分派", comment: "")
        case "completed": NSLocalizedString("已完成", comment: "")
        case "stopped": NSLocalizedString("已停止", comment: "")
        case "failed": NSLocalizedString("执行出错", comment: "")
        default: NSLocalizedString("上次记录", comment: "")
        }
    }
}
