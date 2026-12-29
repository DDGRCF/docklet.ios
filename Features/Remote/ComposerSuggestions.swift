import SwiftUI

struct ComposerSuggestions: View {
    let chat: RemoteChat
    let space: RemoteWorkspace
    let token: ComposerToken
    let insert: (String, AgentReference?) -> Void
    @State private var results: [String] = []

    private var agents: [RemoteEntry] {
        guard !token.command, chat.message.references.count < 3 else { return [] }
        let excluded = Set(chat.message.references.map(\.id) + [chat.entry.sessionID])
        return Array(space.live.lazy.filter {
            $0.backend == 3 && !$0.isDesktop && !$0.sessionID.isEmpty && !excluded.contains($0.sessionID)
                && (token.matches($0.label) || token.matches($0.tool))
        }.prefix(3))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !agents.isEmpty || !results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(agents) { item in
                        Button {
                            insert(token.prefix + token.trailing, AgentReference(item))
                        } label: {
                            HStack {
                                AgentIcon(tool: item.tool, size: 19)
                                Text(verbatim: item.label).lineLimit(1)
                                Spacer()
                                Text("只读引用").font(.caption).foregroundStyle(.secondary)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.accessibilityIdentifier("reference-" + item.sessionID)
                    }
                    ForEach(results.prefix(max(1, 5 - agents.count)), id: \.self) { suggestion in
                        Button { insert(token.inserting(suggestion), nil) } label: {
                            Label(suggestion, systemImage: token.command ? "slash.circle" : "doc")
                                .font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background(SidekickStyle.surface, in: .rect(cornerRadius: 18))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
            }
        }
        .task(id: token) {
            results = []
            do {
                try await Task.sleep(for: .milliseconds(180))
                let options: [String]
                if token.command {
                    let reply = try await chat.link.call("list_commands", chat.fields, "commands")
                    options = reply.rows("commands").map { $0.string("name") }.filter(token.matches)
                } else {
                    let reply = try await chat.link.call("list_files", ["session_id": chat.entry.sessionID,
                        "cwd": chat.entry.cwd, "query": token.query, "limit": 10], "files")
                    options = reply.rows("files").map { $0.string("rel_path") }
                }
                try Task.checkCancellation()
                var seen = Set<String>()
                results = Array(options.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(5))
            } catch { /* 文件选择器单独报告错误，补全不打断输入。 */ }
        }
    }
}
