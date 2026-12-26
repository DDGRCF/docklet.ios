import SwiftUI

func groupStageName(_ value: String) -> String {
    switch value {
    case "answer", "review", "summary": NSLocalizedString("正在输入…", comment: "")
    case "stopped": NSLocalizedString("已停止讨论", comment: "")
    case "interrupted": NSLocalizedString("讨论中断，未自动重发", comment: "")
    default: ""
    }
}

struct AgentGroupsView: View {
    let channel: @MainActor () -> (any ChatChannel)?
    @State private var client = GroupClient()
    @State private var avatars: AgentIdentities

    init(stationID: String, channel: @escaping @MainActor () -> (any ChatChannel)?) {
        self.channel = channel
        _avatars = State(initialValue: AgentIdentities(stationId: stationID, groupMembers: true))
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var editing = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if client.busy && client.room == nil { ProgressView().controlSize(.small) }
                if client.offline { Text("暂时无法同步群聊，正在重试。").foregroundStyle(.secondary) }
                if client.failed { Text("操作未确认，请先核对群记录再重试。").foregroundStyle(.red) }
                if !client.loaded {
                    ProgressView()
                } else if let room = client.room {
                    GroupChat(room: room, avatars: avatars, busy: client.busy, channel: channel,
                              attachmentsSupported: client.attachmentsSupported) { command, files in
                        if files.isEmpty { return await client.submit(channel(), command) }
                        return await client.submit(channel(), command) { link in
                            try await GroupMedia.upload(files, room: room.id, link: link, current: channel)
                        }
                    }.id(room.id)
                } else if client.rooms.isEmpty {
                    ContentUnavailableView {
                        Label("还没有群聊", systemImage: "person.3")
                    } description: {
                        Text("选择 2–3 位成员")
                    } actions: {
                        Button("新建群聊") { editing = true }
                    }
                } else {
                    List(client.rooms) { room in
                        Button { client.select(room) } label: {
                            HStack {
                                HStack(spacing: -10) {
                                    ForEach(room.members, id: \.self) { tool in
                                        GroupPortrait(store: avatars, room: room, tool: tool, size: 30)
                                            .padding(2)
                                            .background(SidekickStyle.surface, in: Circle())
                                            .overlay(Circle().strokeBorder(SidekickStyle.paper, lineWidth: 1.5))
                                    }
                                }
                                VStack(alignment: .leading) {
                                    Text(room.name).font(.headline)
                                    Text(room.members.map { room.identity(avatars, $0).name }.joined(separator: " · "))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(groupStageName(room.stage)).font(.caption)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
            .background(SidekickStyle.paper)
            .navigationTitle(client.room?.name ?? NSLocalizedString("Agent 群聊", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回", systemImage: "chevron.backward") {
                        if client.room == nil { dismiss() } else { client.select(nil) }
                    }.disabled(client.busy)
                }
                ToolbarItem(placement: .primaryAction) {
                    if client.loaded && (client.room?.run ?? "").isEmpty {
                        if client.room == nil {
                            Button("新建群聊", systemImage: "plus") { editing = true }
                        } else {
                            Button("管理群聊", systemImage: "slider.horizontal.3") { editing = true }
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(client.busy)
        .sheet(isPresented: $editing) {
            GroupEditor(client: client, avatars: avatars, channel: channel)
        }
        .task(id: (client.room?.id ?? "") + String(editing || phase != .active)) {
            guard !editing, phase == .active else { return }
            while !Task.isCancelled {
                await client.refresh(channel())
                let active = !(client.room?.run ?? "").isEmpty && !client.offline
                try? await Task.sleep(for: .milliseconds(active ? 1000 : 3500))
            }
        }
    }
}

private struct GroupEditor: View {
    let client: GroupClient
    let avatars: AgentIdentities
    let channel: @MainActor () -> (any ChatChannel)?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var members: [String] = []
    @State private var deleting = false
    @State private var request = UUID().uuidString

    private func submit(_ action: String) {
        let body: Fields = ["action": action, "group_id": client.room?.id ?? "",
                            "revision": String(client.room?.revision ?? 0), "request_id": request,
                            "name": name.trimmingCharacters(in: .whitespacesAndNewlines), "members": members]
        let before = client.room
        Task {
            guard await client.submit(channel(), body) else { return }
            if let before {
                let remaining = client.room?.members ?? []
                for tool in before.members where !remaining.contains(tool) {
                    avatars.clear(before.avatarKey(tool))
                }
            }
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("群聊名称", text: $name)
                Section("选择 2–3 位成员") {
                    ForEach(client.available, id: \.self) { member in
                        Toggle(member.capitalized, isOn: Binding(
                            get: { members.contains(member) },
                            set: { enabled in
                                if enabled { members.append(member) }
                                else { members.removeAll { $0 == member } }
                            }
                        ))
                    }
                    if client.available.count < 2 { Text("工作站上至少需要两种可用工具（Codex、Claude、Pi）。") }
                }
                Text("群内消息和附件对已配对设备可见。发言成员的模型服务商会收到近期群消息和本轮可解析的附件内容。")
                if client.room != nil {
                    Text("新成员也能看到保留的群记录。")
                    Button("删除群聊", role: .destructive) { deleting = true }
                        .confirmationDialog("删除群聊", isPresented: $deleting) {
                            Button("删除群聊", role: .destructive) { submit("delete") }
                        } message: { Text("删除后，所有已配对设备都将失去该群的消息记录。") }
                }
                if client.failed { Text("操作未确认，请先核对群记录再重试。").foregroundStyle(.red) }
            }
            .navigationTitle(client.room == nil ? NSLocalizedString("新建群聊", comment: "") : NSLocalizedString("管理群聊", comment: ""))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存群聊") { submit(client.room == nil ? "create" : "edit") }
                        .disabled(!(2...3).contains(members.count) || !(1...120).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count))
                }
            }
            .disabled(client.busy)
        }
        .interactiveDismissDisabled(client.busy)
        .onAppear {
            name = client.room?.name ?? ""
            members = (client.room?.members ?? []).filter { client.available.contains($0) }
            client.failed = false
        }
    }
}

private struct GroupChat: View {
    let room: AgentRoom
    let avatars: AgentIdentities
    let busy: Bool
    let channel: @MainActor () -> (any ChatChannel)?
    let attachmentsSupported: Bool
    let submit: @MainActor (Fields, [PreviewFile]) async -> Bool
    @State private var cache = MediaCache()
    @State private var editor: GroupEditorTarget?
    @State private var mentionTarget: (seq: Int, tool: String)?
    @State private var followBottom = true
    @State private var unseen = false

    private func edit(_ tool: String) {
        if room.members.contains(tool) { editor = GroupEditorTarget(id: tool) }
    }

    var body: some View {
        let typingMembers = room.typing
        ScrollViewReader { scroll in
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if room.posts.isEmpty {
                            VStack(spacing: 12) {
                                HStack(spacing: 12) {
                                    ForEach(room.members, id: \.self) { member in
                                        Button { edit(member) } label: {
                                            GroupPortrait(store: avatars, room: room, tool: member, size: 60)
                                        }.buttonStyle(.plain)
                                    }
                                }
                                Text(room.members.map { room.identity(avatars, $0).name }.joined(separator: " · ")).font(.headline)
                                Text("发条消息，和大家聊聊。").font(.subheadline).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity).padding(.vertical, 40)
                        }
                        ForEach(Array(room.posts.enumerated()), id: \.element.id) { index, post in
                            let prev = index > 0 ? room.posts[index - 1] : nil
                            let newTopic = index > 0 && (post.kind == "question" || (prev.map {
                                let cur = post.fields.number("topic_seq")
                                return cur > 0 && $0.fields.number("topic_seq") != cur
                            } ?? false))
                            VStack(alignment: .leading, spacing: 0) {
                                if newTopic {
                                    Divider().padding(.vertical, 14)
                                } else if index > 0 {
                                    Spacer().frame(height: (post.kind == "review" || post.kind == "summary") ? 12 : 14)
                                }
                                GroupPostView(post: post, room: room, avatars: avatars, cache: cache, channel: channel, edit: edit) { tool in
                                    mentionTarget = ((mentionTarget?.seq ?? 0) + 1, tool)
                                }
                            }.id(post.id)
                        }
                        if !typingMembers.isEmpty {
                            Spacer().frame(height: room.posts.isEmpty ? 0 : 14)
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(typingMembers, id: \.self) { tool in
                                    GroupTypingRow(room: room, tool: tool, avatars: avatars)
                                }
                            }.id("typing-tail")
                        }
                        Color.clear.frame(height: 1).id("bottom-anchor")
                            .onAppear { followBottom = true; unseen = false }
                            .onDisappear { followBottom = false }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .frame(maxWidth: SidekickStyle.readingWidth)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: room.posts.last?.id, initial: true) { _, last in
                    if followBottom {
                        if let last { scroll.scrollTo(last, anchor: .bottom) }
                    } else if last != nil {
                        unseen = true
                    }
                }
                .onChange(of: typingMembers) { _, next in
                    if followBottom && !next.isEmpty {
                        withAnimation(.easeOut(duration: 0.16)) {
                            scroll.scrollTo("typing-tail", anchor: .bottom)
                        }
                    }
                }
                if unseen {
                    Button {
                        unseen = false
                        followBottom = true
                        withAnimation(.easeOut(duration: 0.2)) {
                            scroll.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    } label: {
                        Label("新消息", systemImage: "chevron.down")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(SidekickStyle.prompt, in: Capsule())
                            .overlay(Capsule().strokeBorder(SidekickStyle.accent.opacity(0.3), lineWidth: 0.5))
                            .shadow(radius: 3, y: 1)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 12)
                }
            }
        }
        .onChange(of: room.members) { editor = nil }
        .sheet(item: $editor) { target in
            AgentAvatarEditor(store: avatars, sessionKey: room.avatarKey(target.id), tool: target.id)
        }
        GroupComposer(room: room, avatars: avatars, busy: busy, attachmentsSupported: attachmentsSupported, mentionTarget: mentionTarget, submit: submit)
    }
}

private struct GroupTypingRow: View {
    let room: AgentRoom
    let tool: String
    let avatars: AgentIdentities

    var body: some View {
        HStack(spacing: 9) {
            GroupPortrait(store: avatars, room: room, tool: tool, size: 34)
            HStack(spacing: 8) {
                Text(verbatim: room.identity(avatars, tool).name + " · " +
                     (room.stage == "review" ? NSLocalizedString("在看大家发言…", comment: "") : NSLocalizedString("思考中…", comment: "")))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                ProgressView().controlSize(.mini)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(SidekickStyle.surface, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(SidekickStyle.rule, lineWidth: 0.5))
        }
    }
}

private struct GroupPostView: View {
    let post: GroupMessage
    let room: AgentRoom
    let avatars: AgentIdentities
    let cache: MediaCache
    let channel: @MainActor () -> (any ChatChannel)?
    let edit: (String) -> Void
    let mention: (String) -> Void

    var body: some View {
        if post.kind == "question" {
            VStack(alignment: .leading, spacing: 5) {
                if !post.mentions.isEmpty {
                    Text(post.mentions.map { "@" + $0.capitalized }.joined(separator: "  "))
                        .font(.caption.weight(.medium)).foregroundStyle(SidekickStyle.accent)
                }
                ForEach(post.attachments) { file in
                    GroupAttachment(file: file, cache: cache, channel: channel)
                }
                if !post.text.isEmpty { Text(verbatim: post.text).textSelection(.enabled) }
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(SidekickStyle.prompt, in: .rect(cornerRadius: 21))
            .padding(.leading, 44)
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            let followUp = post.kind == "review" || post.kind == "summary"
            let memberPresent = room.members.contains(post.author)
            HStack(alignment: .top, spacing: 9) {
                Button { edit(post.author) } label: {
                    GroupPortrait(store: avatars, room: room, tool: post.author, size: 38)
                }.buttonStyle(.plain).disabled(!memberPresent)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(verbatim: room.identity(avatars, post.author).name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if followUp {
                            Text("接话")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(SidekickStyle.accent)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(SidekickStyle.accent.opacity(0.14), in: Capsule())
                        }
                        Spacer(minLength: 4)
                        if post.kind != "error" && !post.text.isEmpty {
                            Button {
                                UIPasteboard.general.string = post.text
                            } label: {
                                Image(systemName: "doc.on.doc").font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("复制")
                        }
                        if memberPresent {
                            Button {
                                mention(post.author)
                            } label: {
                                Image(systemName: "at").font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: "@ " + room.identity(avatars, post.author).name))
                        }
                    }
                    if post.kind == "error" {
                        Text(post.text == "timeout" ? NSLocalizedString("等待回答超时", comment: "") : NSLocalizedString("未收到有效回答", comment: ""))
                            .foregroundStyle(.red)
                    } else if followUp {
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(SidekickStyle.accent.opacity(0.45))
                                .frame(width: 2)
                            MessageProse(source: post.text, term: "")
                        }.fixedSize(horizontal: false, vertical: true)
                    } else {
                        MessageProse(source: post.text, term: "")
                    }
                }
            }
        }
    }
}
