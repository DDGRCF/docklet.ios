import SwiftUI
import QuickLook

struct GroupComposer: View {
    let room: AgentRoom
    let faces: GroupFaces
    let names: [String: String]
    let reactions: GroupReactions
    @Environment(\.scenePhase) private var phase
    let client: GroupClient
    let space: GroupHost
    let mentionTarget: (seq: Int, tool: String)?
    @State private var files: [PreviewFile] = []
    @State private var media = GroupMedia()
    @State private var preview: URL?
    @State private var text = ""
    @State private var cursor = 0
    @State private var selected: Set<String> = []
    @State private var discuss = true
    @State private var requestID = UUID().uuidString
    @State private var submitting: Task<Void, Never>?
    @State private var picking = false
    @State private var focused = false

    private var tags: GroupMentions { GroupMentions(names) }
    private var targets: [String]? {
        room.targets(text, selected: selected, names: names, allowUnknown: discuss && client.listenersSupported)
    }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var query: Range<String.Index>? {
        guard focused, cursor >= 0, cursor <= text.utf16.count,
              let range = Range(NSRange(location: cursor, length: 0), in: text) else { return nil }
        return tags.query(in: text, cursor: range.lowerBound)
    }
    private var expanded: Bool { !files.isEmpty || focused || !text.isEmpty || picking || !selected.isEmpty }
    private var running: Bool { !room.run.isEmpty }
    private var hasDraft: Bool { !trimmed.isEmpty || !files.isEmpty }

    private func acknowledge() {
        files = []
        media.reset()
        selected = []
        text = ""
        cursor = 0
        picking = false
        focused = false
        client.failed = false
        requestID = UUID().uuidString
    }

    private func send() {
        guard !client.busy, submitting == nil, let targets,
              let command = client.sendCommand(room, request: requestID, text: trimmed, targets: targets,
                                               discuss: discuss, names: names) else { return }
        let draft = files
        submitting = Task {
            defer { submitting = nil }
            let sent: Bool
            if draft.isEmpty {
                sent = await client.submit(space.link, command)
            } else {
                sent = await client.submit(space.link, command) { link in
                    try await media.upload(draft, room: room.id, link: link) { space.link }
                }
            }
            if sent {
                if let current = client.room, phase == .active, !space.linkedChat {
                    reactions.sent(previous: room, current: current, command: command, faces: faces, sessions: client.sessions)
                }
                acknowledge()
            } else if client.invalidateReceipts { media.reset() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if room.stage == "updating" || (room.stage != "idle" && !running) {
                Text(groupStageName(room.stage)).font(.footnote).foregroundStyle(.secondary)
            }
            if room.stage == "stopped" && room.profiles.values.contains(where: \.bound) {
                Text("已投递的任务请在原会话中停止。").font(.caption).foregroundStyle(.secondary)
            }
            if !files.isEmpty && discuss && client.listenersSupported {
                Text("允许接话时，其他成员也能读取本轮附件。").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                if !files.isEmpty { attachments.disabled(client.busy) }
                if !selected.isEmpty { chips.disabled(client.busy) }
                ComposerRows(expanded: expanded) {
                    if client.attachmentsSupported {
                        GroupFilePicker(files: $files).disabled(client.busy)
                    } else if !expanded { mentionButton }
                } field: {
                    field
                } tools: {
                    mentionButton
                    if query != nil || picking { candidates }
                    else { options }
                } trailing: {
                    trailing
                }
            }
            .padding(8)
            .modifier(ComposerSurface(focused: focused))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: SidekickStyle.readingWidth).frame(maxWidth: .infinity)
        .background(SidekickStyle.paper)
        .onChange(of: room.revision) {
            if !client.busy && room.acknowledged(requestID) != nil { acknowledge() }
        }
        .onChange(of: files.map(\.id)) { _, ids in
            media.retain(ids)
            requestID = UUID().uuidString
        }
        .onChange(of: text) { old, next in
            requestID = UUID().uuidString
            guard focused, let targets else { return }
            let tools = targets.isEmpty ? room.members : targets
            for tool in tools {
                reactions.controller(tool)?.onType(delta: next.count - old.count, text: next, cursor: cursor)
            }
        }
        .onChange(of: selected) { requestID = UUID().uuidString }
        .onChange(of: discuss) { requestID = UUID().uuidString }
        .onChange(of: mentionTarget?.seq) {
            guard let tool = mentionTarget?.tool, room.members.contains(tool), !client.busy else { return }
            selected.insert(tool)
            focused = true
        }
    }

    private var field: some View {
        GroupDraftField(text: $text, cursor: $cursor, focused: $focused, names: names, enabled: !client.busy)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .leading) {
                if text.isEmpty {
                    Text(targets?.isEmpty == false ? NSLocalizedString("发给选中的成员，群内可见", comment: "")
                         : NSLocalizedString("发消息，或 @ 成员", comment: ""))
                        .lineLimit(1).foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
    }

    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(files) { file in
                    HStack(spacing: 0) {
                        Button { preview = file.url } label: {
                            AttachmentLabel(name: file.name, size: file.size, thumbnail: nil)
                                .frame(maxWidth: 168)
                        }.buttonStyle(.plain)
                        Button("移除", systemImage: "xmark.circle.fill") {
                            files.removeAll { $0.id == file.id }
                        }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }.padding(.leading, 6).background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
                }
            }
        }.quickLookPreview($preview)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(selected.sorted(), id: \.self) { tool in
                    Button { selected.remove(tool) } label: {
                        Label("@" + (names[tool] ?? tool.capitalized), systemImage: "xmark.circle.fill")
                            .font(.footnote.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 6)
                            .background(SidekickStyle.prompt, in: Capsule())
                            .foregroundStyle(room.members.contains(tool) ? SidekickStyle.accent : .red)
                    }.frame(minHeight: 44)
                }
            }
        }
    }

    private var mentionButton: some View {
        Button { picking.toggle(); focused = true } label: {
            Image(systemName: "at").font(.system(size: 19, weight: .medium))
                .foregroundStyle(picking || query != nil ? SidekickStyle.accent : Color.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("选择发言成员").disabled(client.busy)
    }

    private var choices: [String] {
        guard let query else { return room.members }
        let phrase = text[query].dropFirst().lowercased()
        return room.members.filter { tool in
            tool.hasPrefix(phrase) || tags.tag(tool).dropFirst().lowercased().hasPrefix(phrase)
        }
    }

    private var candidates: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(choices, id: \.self) { tool in
                    Button {
                        if !selected.insert(tool).inserted { selected.remove(tool) }
                        if let query {
                            cursor = text[..<query.lowerBound].utf16.count
                            text.removeSubrange(query)
                        }
                        picking = false
                        focused = true
                    } label: {
                        HStack(spacing: 4) {
                            GroupPortrait(faces: faces, room: room, tool: tool, size: 22)
                            Text(verbatim: names[tool] ?? tool.capitalized).lineLimit(1)
                        }
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 10).frame(minHeight: 32)
                        .background(SidekickStyle.prompt, in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.disabled(client.busy)
    }

    @ViewBuilder private var options: some View {
        if targets == nil && !selected.isSubset(of: room.members) {
            Text("请移除已离群的点名。").font(.caption).foregroundStyle(.red)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Toggle(isOn: $discuss) {
                        Label("允许接话", systemImage: discuss ? "checkmark" : "bubble.left.and.bubble.right")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(discuss ? SidekickStyle.accent : Color.secondary)
                            .padding(.horizontal, 10).frame(minHeight: 34)
                            .background(discuss ? SidekickStyle.prompt : Color.clear, in: Capsule())
                            .overlay(Capsule().strokeBorder(SidekickStyle.rule))
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.toggleStyle(.button).buttonStyle(.plain).disabled(client.busy)
                    if targets == nil { Text("请检查 @ 成员名称").font(.caption).foregroundStyle(.red) }
                    else if targets?.isEmpty == false { Text("群内可见").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if client.uploading {
            Button("取消上传", systemImage: "xmark.circle") { submitting?.cancel() }
                .labelStyle(.iconOnly).frame(width: 44, height: 44)
        } else if client.busy {
            ProgressView().frame(width: 44, height: 44)
        } else {
            if running {
                Button("停止讨论", systemImage: "stop.fill") {
                    let command: Fields = ["action": "stop", "group_id": room.id, "request_id": room.run]
                    Task { _ = await client.submit(space.link, command) }
                }.labelStyle(.iconOnly).buttonStyle(MessageButtonStyle())
            }
            if !running || (client.interjectionsSupported && hasDraft) {
                ComposerSendButton(ready: targets != nil && trimmed.utf8.count <= 8192 && hasDraft &&
                                   (files.isEmpty || client.attachmentsSupported), action: send)
                    .accessibilityLabel("发送到群聊")
                    .accessibilityIdentifier("groupSend")
            }
        }
    }
}
