import SwiftUI

/// 由工作站统一处理活动会话导航，群模块仅提供核实过的成员链接。
struct WorkspaceGroups: View {
    let space: RemoteWorkspace
    @State private var linkedChat = false
    @Environment(\.scenePhase) private var phase

    private func open(_ target: GroupSession, valid: @MainActor () -> Bool) async throws -> Bool {
        guard let link = space.link else { return false }
        let snapshot = try await link.call("list_sessions", [:], "sessions")
        guard !Task.isCancelled, space.link === link, phase == .active, valid(),
              let entry = snapshot.rows("sessions").map({ RemoteEntry($0) }).first(where: {
                  !$0.terminal && $0.tool == target.tool && $0.sessionID == target.id && $0.conversation == target.conversation
              }) else { return false }
        if space.chat?.entry.id != entry.id || space.chat?.conversation != target.conversation {
            try space.activate(entry)
        }
        linkedChat = true
        return true
    }

    var body: some View {
        AgentGroupsView(space: GroupHost(avatars: space.avatars, channel: { space.link }, busy: space.busy,
                                         linkedChat: linkedChat, reconnect: space.reconnect,
                                         linkGroup: space.linkGroup, open: open))
            .fullScreenCover(isPresented: $linkedChat) {
                NavigationStack {
                    Group {
                        if let chat = space.chat {
                            if let pipe = chat.pty {
                                TerminalPane(chat: chat, space: space, pipe: pipe, side: false, collapsed: false)
                            } else {
                                ConversationView(remote: chat, space: space)
                                    .id(ObjectIdentifier(chat)).task { await chat.load(chat.link) }
                            }
                        } else { Text("原会话离线") }
                    }.toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("返回群聊", systemImage: "chevron.backward") { linkedChat = false }
                        }
                    }
                }
            }
    }
}
