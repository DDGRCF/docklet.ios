import SwiftUI

/// 标题区独立于消息列表，头像手势不抢占旁边进入子任务列表的按钮。
struct ConversationTitle: View {
    let chat: RemoteChat
    let title: String
    let avatar: AgentIdentity?
    let phase: String
    let controller: AgentAvatarController
    let edit: () -> Void

    private var tasks: [SessionTask] {
        guard chat.connected, !chat.closed, !chat.entry.sessionID.isEmpty else { return [] }
        return chat.tasks
    }

    var body: some View {
        HStack(spacing: 6) {
            if avatar != nil {
                heading
                    .onTapGesture(count: 2) { signature() }
                    .onTapGesture { interact() }
                    .onLongPressGesture { edit() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { interact() }
                    .accessibilityAction(named: Text("招牌动作")) { signature() }
                    .accessibilityAction(named: Text("avatar.sheet_title")) { edit() }
                    .accessibilityHint("轻点互动，轻点两次表演招牌动作，长按编辑头像")
            } else {
                Button(action: edit) { heading }
                    .buttonStyle(.plain)
                    .accessibilityHint("avatar.sheet_title")
            }
            if !tasks.isEmpty {
                Button {
                    chat.panel = .related
                } label: {
                    SessionTaskCount(tasks: tasks)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("关联会话")
                .accessibilityIdentifier("chatTasks")
                .layoutPriority(1)
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 7) {
            AgentIconOrAvatar(tool: chat.entry.tool, identity: avatar, iconSize: 20, avatarSize: 30,
                              phase: phase, controller: controller, badge: true)
                .fixedSize()
            Text(verbatim: title).font(.headline).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(.primary)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier("chatAvatar")
    }

    private func interact() {
        if controller.tap() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        else { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    private func signature() {
        controller.signature()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}
