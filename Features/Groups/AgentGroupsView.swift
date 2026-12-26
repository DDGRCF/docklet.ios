import SwiftUI

private func stageName(_ value: String) -> String {
    switch value {
    case "answer": NSLocalizedString("独立回答", comment: "")
    case "review": NSLocalizedString("互相评议", comment: "")
    case "summary": NSLocalizedString("汇总与分工", comment: "")
    case "stopped": NSLocalizedString("已停止讨论", comment: "")
    case "interrupted": NSLocalizedString("讨论中断，未自动重发", comment: "")
    default: ""
    }
}

struct AgentGroupsView: View {
    let channel: @MainActor () -> (any ChatChannel)?
    @State private var client = GroupClient()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var editing = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if client.busy { ProgressView().controlSize(.small) }
                if client.offline { Text("暂时无法同步群聊，正在重试。").foregroundStyle(.secondary) }
                if client.failed { Text("操作未确认，请先核对群记录再重试。").foregroundStyle(.red) }
                if !client.loaded {
                    ProgressView()
                } else if let room = client.room {
                    GroupChat(room: room, busy: client.busy) { command in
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
                                VStack(alignment: .leading) {
                                    Text(room.name).font(.headline)
                                    Text(room.members.map { $0.capitalized }.joined(separator: " · "))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(stageName(room.stage)).font(.caption)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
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
            GroupEditor(client: client, channel: channel)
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
        Task { if await client.submit(channel(), body) { dismiss() } }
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
        Task {
            if await submit(command) {
                text = ""
                selected = []
                requestID = UUID().uuidString
            }
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 18) {
                    if room.posts.isEmpty { Text("发一个目标，让成员各自回答。").foregroundStyle(.secondary) }
                    ForEach(room.posts) { post in GroupPostView(post: post).id(post.id) }
                }.padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: room.posts.last?.id, initial: true) { _, last in
                if let last { scroll.scrollTo(last, anchor: .bottom) }
            }
        }
        Divider()
        VStack(spacing: 8) {
            if room.stage != "idle" {
                HStack {
                    Text(stageName(room.stage)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !room.run.isEmpty {
                        Button("停止讨论", role: .destructive) {
                            let command: Fields = ["action": "stop", "group_id": room.id, "request_id": room.run]
                            Task { _ = await submit(command) }
                        }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(room.members, id: \.self) { member in
                        Button {
                            if !selected.insert(member).inserted { selected.remove(member) }
                        } label: {
                            HStack {
                                if selected.contains(member) { Image(systemName: "checkmark") }
                                Text("@" + member.capitalized)
                            }
                        }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            if targets == nil { Text("请检查 @ 成员名称").foregroundStyle(.red) }
            if count > 1 {
                Toggle(isOn: $discuss) {
                    Text("自动评议与汇总")
                    Text(String(format: NSLocalizedString("最多 %lld 次调用", comment: ""), discuss ? count * 2 + 1 : count))
                }.font(.caption)
            }
            HStack {
                TextField(targets?.isEmpty == false ? NSLocalizedString("发给选中的成员，群内可见", comment: "") : NSLocalizedString("向全员提问，或点选 @ 成员", comment: ""), text: $text, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                Button("发送到群聊", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly).font(.title)
                    .disabled(!room.run.isEmpty || targets == nil || !(1...8192).contains(trimmed.utf8.count))
            }
        }
        .padding().disabled(busy)
        .onChange(of: room.members) { selected = [] }
        .onChange(of: text) { requestID = UUID().uuidString }
        .onChange(of: selected) { requestID = UUID().uuidString }
        .onChange(of: discuss) { requestID = UUID().uuidString }
    }
}

private struct GroupPostView: View {
    let post: GroupMessage

    var body: some View {
        let user = post.kind == "question"
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(user ? NSLocalizedString("你", comment: "") : post.author.capitalized).bold()
                Text(stageName(post.kind) + " #" + String(post.id)).foregroundStyle(.secondary)
            }.font(.subheadline)
            if !post.mentions.isEmpty {
                Text(post.mentions.map { "@" + $0.capitalized }.joined(separator: " ")).foregroundStyle(.tint)
            }
            if post.kind == "error" {
                Text(post.text == "timeout" ? NSLocalizedString("等待回答超时", comment: "") : NSLocalizedString("未收到有效回答", comment: ""))
                    .foregroundStyle(.red)
            } else {
                Text(post.text).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }
}
