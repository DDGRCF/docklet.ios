import SwiftUI

struct GroupComposer: View {
    let room: AgentRoom
    let avatars: AgentIdentities
    let effects: GroupEffects
    let busy: Bool
    let submit: @MainActor (Fields) async -> Bool
    @State private var text = ""
    @State private var selected: Set<String> = []
    @State private var discuss = true
    @State private var requestID = UUID().uuidString

    private var targets: [String]? { room.targets(text, selected: selected) }
    private var count: Int { targets?.isEmpty == false ? targets?.count ?? 0 : room.members.count }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        guard let targets else { return }
        let command: Fields = ["action": "send", "group_id": room.id, "revision": String(room.revision),
                               "request_id": requestID, "text": trimmed, "mentions": targets, "brief": !discuss]
        let recipients = targets.isEmpty ? room.members : targets
        Task {
            if await submit(command) {
                for member in recipients { effects.controller(member).onSend() }
                text = ""
                selected = []
                picking = false
                requestID = UUID().uuidString
            }
        }
    }

    @State private var picking = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool { focused || !text.isEmpty || picking || !selected.isEmpty }
    private var running: Bool { !room.run.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if room.stage != "idle" {
                HStack(spacing: 8) {
                    if running { ProgressView().controlSize(.mini) }
                    let names = room.typing.map { room.identity(avatars, $0).name }.joined(separator: "、")
                    Text(names.isEmpty ? groupStageName(room.stage) : String(format: NSLocalizedString("%@ 正在输入…", comment: ""), names))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.leading, 8)
            }
            VStack(alignment: .leading, spacing: 0) {
                if picking || !selected.isEmpty { memberPicker }
                // 保持同一个输入框，展开操作栏时保留光标和输入法的组词状态。
                HStack(spacing: 4) {
                    if !expanded { mentionButton }
                    TextField(
                        targets?.isEmpty == false
                            ? NSLocalizedString("发给选中的成员，群内可见", comment: "")
                            : NSLocalizedString("发消息，或 @ 成员", comment: ""),
                        text: $text, axis: .vertical
                    )
                    .focused($focused).lineLimit(1...(expanded ? 6 : 1)).autocorrectionDisabled()
                    .padding(.horizontal, expanded ? 12 : 0)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { focused = true }
                    .accessibilityIdentifier("groupDraft")
                    if !expanded { trailing }
                }
                if expanded {
                    HStack(spacing: 0) {
                        mentionButton
                        options
                        Spacer(minLength: 0)
                        trailing
                    }.transition(.opacity)
                }
            }
            .padding(8)
            .modifier(ComposerSurface(focused: focused))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
        }
        .disabled(busy)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: SidekickStyle.readingWidth).frame(maxWidth: .infinity)
        .background(SidekickStyle.paper)
        .onChange(of: room.members) { selected = []; picking = false }
        .onChange(of: text) { before, after in
            requestID = UUID().uuidString
            guard !after.isEmpty, let targets else { return }
            for member in (targets.isEmpty ? room.members : targets) {
                effects.controller(member).onType(delta: after.count - before.count, text: after, cursor: after.count)
            }
        }
        .onChange(of: selected) { requestID = UUID().uuidString }
        .onChange(of: discuss) { requestID = UUID().uuidString }
    }

    private var mentionButton: some View {
        Button { picking.toggle() } label: {
            Image(systemName: "at").font(.system(size: 19, weight: .medium))
                .foregroundStyle(picking || !selected.isEmpty ? SidekickStyle.accent : Color.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("选择发言成员")
    }

    private var memberPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(room.members.filter { picking || selected.contains($0) }, id: \.self) { member in
                    let active = selected.contains(member)
                    Button {
                        if !selected.insert(member).inserted { selected.remove(member) }
                    } label: {
                        HStack(spacing: 4) {
                            if active { Image(systemName: picking ? "checkmark" : "xmark").font(.caption2.bold()) }
                            GroupPortrait(store: avatars, room: room, tool: member, size: 21)
                            Text(verbatim: "@" + member.capitalized)
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(active ? SidekickStyle.accent : Color.primary)
                        .padding(.horizontal, 11).frame(minHeight: 32)
                        .background(active ? SidekickStyle.prompt : Color.clear, in: Capsule())
                        .overlay(Capsule().strokeBorder(SidekickStyle.rule))
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(.horizontal, 6)
        }
    }

    @ViewBuilder private var options: some View {
        if targets == nil {
            Text("请检查 @ 成员名称").font(.caption).foregroundStyle(.red)
        } else if count == 1 {
            Text("群内可见").font(.caption).foregroundStyle(.secondary)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Toggle(isOn: $discuss) {
                        HStack(spacing: 5) {
                            Image(systemName: discuss ? "checkmark" : "bubble.left.and.bubble.right")
                            Text("允许接话")
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(discuss ? SidekickStyle.accent : Color.secondary)
                        .padding(.horizontal, 10).frame(minHeight: 34)
                        .background(discuss ? SidekickStyle.prompt : Color.clear, in: Capsule())
                        .overlay(Capsule().strokeBorder(SidekickStyle.rule))
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }.toggleStyle(.button).buttonStyle(.plain)
                    Text(String(format: NSLocalizedString("最多 %lld 次调用", comment: ""), discuss ? count + 1 : count))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if busy {
            ProgressView().frame(width: 44, height: 44)
        } else if running {
            Button("停止讨论", systemImage: "stop.fill") {
                let command: Fields = ["action": "stop", "group_id": room.id, "request_id": room.run]
                Task { _ = await submit(command) }
            }.labelStyle(.iconOnly).buttonStyle(MessageButtonStyle())
        } else {
            ComposerSendButton(ready: targets != nil && (1...8192).contains(trimmed.utf8.count), action: send)
                .accessibilityLabel("发送到群聊")
                .accessibilityIdentifier("groupSend")
        }
    }
}
