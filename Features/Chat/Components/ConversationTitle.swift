import SwiftUI

/// 伙伴与标题共用一次手势区域，右侧子任务保持独立的触控和读屏焦点。
struct ConversationTitle: View {
    let chat: RemoteChat
    let title: String
    let avatar: AgentIdentity?
    let phase: String
    let controller: AgentAvatarController
    let edit: () -> Void
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var textSize

    private var tasks: [SessionTask] {
        guard chat.connected, !chat.closed, !chat.entry.sessionID.isEmpty else { return [] }
        return chat.tasks
    }

    private var status: SessionStatus? {
        switch phase {
        case "approval": .approval
        case "question": .question
        case "thinking": .thinking
        case "working": .working
        case "failed": .failed
        case "dispatch": .offline
        case "stopped": .closed
        default: nil
        }
    }

    var body: some View {
        HStack(spacing: 4) {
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
                    .accessibilityIdentifier("chatAvatar")
            } else {
                Button(action: edit) { heading }
                    .buttonStyle(.plain)
                    .accessibilityHint("avatar.sheet_title")
                    .accessibilityIdentifier("editConversationAvatar")
            }
            if !tasks.isEmpty {
                Button {
                    chat.panel = .related
                } label: {
                    SessionTaskCount(tasks: tasks, compact: width == .compact || textSize.isAccessibilitySize)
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
        let name = avatar?.name ?? chat.entry.tool
        let subtitle = name.localizedCaseInsensitiveCompare(title) == .orderedSame ? "" : name
        return HStack(spacing: 6) {
            // 只创建一个动画实例。标题退让时，伙伴的手势、动作和视线保持连续。
            AgentIconOrAvatar(tool: chat.entry.tool, identity: avatar, iconSize: 23, avatarSize: 38,
                              phase: phase, controller: controller)
                .frame(width: avatar == nil ? 30 : 42, height: 44)
                .layoutPriority(2)
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 1) {
                    headline
                    if let status {
                        ViewThatFits(in: .horizontal) {
                            if !subtitle.isEmpty {
                                HStack(spacing: 5) {
                                    Text(verbatim: subtitle).foregroundStyle(.secondary)
                                    Text(verbatim: "·").foregroundStyle(.tertiary)
                                    Text(verbatim: status.title).foregroundStyle(status.tint)
                                }
                            }
                            Text(verbatim: status.title).foregroundStyle(status.tint)
                        }
                        .font(.caption.weight(.medium))
                    } else if !subtitle.isEmpty {
                        Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                headline
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: 44)
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: sessionDescription(title, [name, chat.entry.tool, status?.title])))
    }

    private var headline: some View {
        Text(verbatim: title).font(.headline).foregroundStyle(.primary)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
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
