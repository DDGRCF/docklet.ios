import SwiftUI

struct GroupEditorTarget: Identifiable {
    let id: String
}

extension AgentRoom {
    @MainActor func identity(_ store: AgentIdentities, _ tool: String) -> AgentIdentity {
        store.draftOrDefault(avatarKey(tool), tool: tool)
    }
}

@MainActor final class GroupEffects {
    private var live: [String: AgentAvatarController] = [:]

    func controller(_ member: String) -> AgentAvatarController {
        if let existing = live[member] { return existing }
        let controller = AgentAvatarController()
        live[member] = controller
        return controller
    }
}

struct GroupPortrait: View {
    let store: AgentIdentities
    let room: AgentRoom
    let tool: String
    let size: CGFloat
    var phase: String = "still"
    var controller: AgentAvatarController?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let person = room.identity(store, tool)
        let active = scene == .active && !reduced
        AgentAvatar(identity: person, size: size, phase: active ? phase : "still",
                    controller: active ? controller : nil)
            .overlay(alignment: .bottomTrailing) {
                if size >= 32 {
                    AgentIcon(tool: tool, size: size >= 48 ? 16 : 12).padding(2)
                        .background(SidekickStyle.surface, in: Circle())
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: person.name))
    }
}

/// 小屋只有本地动作和触摸反馈，不持有群消息发送通道。
struct GroupCompanionRoom: View {
    let room: AgentRoom
    let avatars: AgentIdentities
    @State private var effects = GroupEffects()
    @State private var mode = Mode.auto
    @State private var beat = 0
    @State private var leader = 0
    @State private var editor: GroupEditorTarget?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene

    private enum Mode: Int { case auto, chat, play, solo }

    private func pose(_ index: Int) -> String {
        let count = max(1, room.members.count)
        let first = (leader + beat / 2) % count
        let next = (first + 1) % count
        let chat = mode == .chat || (mode == .auto && beat % 4 < 2)
        if mode == .solo || (index != first && index != next) {
            return ["read", "coffee", "stretch"][(index + beat / 2) % 3]
        }
        if chat {
            return index == first ? (beat.isMultiple(of: 2) ? "wave" : "nod")
                                  : (beat.isMultiple(of: 2) ? "thinking" : "laugh")
        }
        return index == first ? (beat.isMultiple(of: 2) ? "jump" : "clap")
                              : (beat.isMultiple(of: 2) ? "surprised" : "spin")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(room.members.enumerated()), id: \.element) { index, tool in
                            VStack(spacing: 12) {
                                Button {
                                    leader = index
                                    beat = 0
                                    effects.controller(tool).tap()
                                } label: {
                                    GroupPortrait(store: avatars, room: room, tool: tool, size: 76,
                                                  phase: pose(index), controller: effects.controller(tool))
                                }.buttonStyle(.plain)
                                Button { editor = GroupEditorTarget(id: tool) } label: {
                                    Text(verbatim: room.identity(avatars, tool).name)
                                        .font(.subheadline.weight(.medium)).lineLimit(1)
                                    Image(systemName: "pencil").font(.caption)
                                }
                            }.frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 30)
                    .background(SidekickStyle.prompt, in: .rect(cornerRadius: 24))
                    Picker("小屋活动", selection: $mode) {
                        Text("自由活动").tag(Mode.auto)
                        Text("闲聊").tag(Mode.chat)
                        Text("切磋").tag(Mode.play)
                        Text("各忙各的").tag(Mode.solo)
                    }.pickerStyle(.segmented)
                    Text("点头像互动，点昵称换形象。小屋活动只在本机播放。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(16)
            }
            .navigationTitle("伙伴小屋").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheet(item: $editor) { target in
                AgentAvatarEditor(store: avatars, sessionKey: room.avatarKey(target.id), tool: target.id)
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: scene == .active && !reduced && editor == nil) {
            guard scene == .active, !reduced, editor == nil else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(2200)) } catch { return }
                beat = (beat + 1) % 12
            }
        }
    }
}
