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
                    GroupChat(room: room, avatars: avatars, busy: client.busy) { command in
                        await client.submit(channel(), command)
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
                                HStack(spacing: -9) {
                                    ForEach(room.members, id: \.self) { tool in
                                        GroupPortrait(store: avatars, room: room, tool: tool, size: 32)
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
                Text("成员使用工作站上的独立 CLI 进程，只传入近期群消息。成员的模型服务商会收到这些内容。")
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
    let submit: @MainActor (Fields) async -> Bool
    @State private var effects = GroupEffects()
    @State private var editor: GroupEditorTarget?
    @State private var showingRoom = false

    private func edit(_ tool: String) {
        if room.members.contains(tool) { editor = GroupEditorTarget(id: tool) }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if room.posts.isEmpty {
                        VStack(spacing: 12) {
                            HStack(spacing: 8) {
                                ForEach(room.members, id: \.self) { member in
                                    Button { edit(member) } label: {
                                        GroupPortrait(store: avatars, room: room, tool: member, size: 60)
                                    }.buttonStyle(.plain)
                                }
                            }
                            Text(room.members.map { room.identity(avatars, $0).name }.joined(separator: " · ")).font(.headline)
                            Text("发条消息，和大家聊聊。").font(.subheadline).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 48)
                    }
                    ForEach(room.posts) { post in
                        GroupPostView(post: post, room: room, avatars: avatars, edit: edit).id(post.id)
                    }
                }
                .padding(16)
                .frame(maxWidth: SidekickStyle.readingWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: room.posts.last?.id, initial: true) { _, last in
                if let last { scroll.scrollTo(last, anchor: .bottom) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    Text(verbatim: room.name).font(.headline).lineLimit(1)
                    ForEach(room.members, id: \.self) { member in
                        let controller = effects.controller(member)
                        GroupPortrait(store: avatars, room: room, tool: member, size: 32,
                                      phase: room.typing.contains(member) ? "thinking" : "idle", controller: controller)
                            .frame(minHeight: 44).contentShape(Rectangle())
                            .onTapGesture { _ = controller.tap() }
                            .onLongPressGesture { edit(member) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { edit(member) }
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("伙伴小屋", systemImage: "house") { showingRoom = true }
            }
        }
        .onChange(of: room.members) {
            editor = nil
            showingRoom = false
        }
        .sheet(item: $editor) { target in
            AgentAvatarEditor(store: avatars, sessionKey: room.avatarKey(target.id), tool: target.id)
        }
        .sheet(isPresented: $showingRoom) {
            GroupCompanionRoom(room: room, avatars: avatars)
        }
        GroupComposer(room: room, avatars: avatars, effects: effects, busy: busy, submit: submit)
    }
}

private struct GroupPostView: View {
    let post: GroupMessage
    let room: AgentRoom
    let avatars: AgentIdentities
    let edit: (String) -> Void

    var body: some View {
        if post.kind == "question" {
            VStack(alignment: .leading, spacing: 5) {
                if !post.mentions.isEmpty {
                    Text(post.mentions.map { "@" + $0.capitalized }.joined(separator: "  "))
                        .font(.caption.weight(.medium)).foregroundStyle(SidekickStyle.accent)
                }
                Text(verbatim: post.text).textSelection(.enabled)
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(SidekickStyle.prompt, in: .rect(cornerRadius: 21))
            .padding(.leading, 40)
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            HStack(alignment: .top, spacing: 10) {
                Button { edit(post.author) } label: {
                    GroupPortrait(store: avatars, room: room, tool: post.author, size: 40)
                }.buttonStyle(.plain).disabled(!room.members.contains(post.author))
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: room.identity(avatars, post.author).name)
                        .font(.subheadline.weight(.semibold))
                    if post.kind == "error" {
                        Text(post.text == "timeout" ? NSLocalizedString("等待回答超时", comment: "") : NSLocalizedString("未收到有效回答", comment: ""))
                            .foregroundStyle(.red)
                    } else {
                        MessageProse(source: post.text, term: "")
                    }
                }
            }
        }
    }
}
