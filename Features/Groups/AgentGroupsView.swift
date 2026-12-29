import SwiftUI

func groupStageName(_ value: String) -> String {
    switch value {
    case "answer", "review", "summary": NSLocalizedString("正在输入…", comment: "")
    case "updating": NSLocalizedString("正在传递补充内容…", comment: "")
    case "stopped": NSLocalizedString("已停止讨论", comment: "")
    case "interrupted": NSLocalizedString("讨论中断，未自动重发", comment: "")
    default: ""
    }
}

@MainActor struct GroupHost {
    let avatars: AgentIdentities
    let channel: @MainActor () -> (any ChatChannel)?
    let busy, linkedChat: Bool
    let reconnect: @MainActor () async -> Void
    let linkGroup: @MainActor (String, String, [(tool: String, conversation: String, sid: String)]) -> Void
    let open: @MainActor (GroupSession, @MainActor () -> Bool) async throws -> Bool
    var link: (any ChatChannel)? { channel() }
}

struct AgentGroupsView: View {
    let space: GroupHost
    @State private var client = GroupClient()
    @State private var drafts = GroupDrafts()
    @State private var avatars: AgentIdentities
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var editing: GroupEditing?

    init(space: GroupHost) {
        self.space = space
        _avatars = State(initialValue: AgentIdentities(stationId: space.avatars.stationId, groupMembers: true))
    }

    private var faces: GroupFaces { GroupFaces(station: space.avatars, group: avatars) }
    private var paused: Bool { editing != nil || phase != .active || space.linkedChat || client.busy }
    private func edit(_ mode: GroupEditing) {
        guard !client.busy, mode == .roles || (client.room?.run ?? "").isEmpty else { return }
        client.failed = false
        editing = mode
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if client.offline {
                    HStack {
                        Text("暂时无法同步群聊，正在重试。").foregroundStyle(.secondary)
                        if space.link == nil {
                            Button("重新连接") { Task { await space.reconnect() } }.disabled(space.busy)
                        }
                    }.font(.footnote).padding(.horizontal)
                }
                if client.failed { Text("操作未确认，请先核对群记录再重试。").font(.footnote).foregroundStyle(.red) }
                if !client.loaded {
                    ProgressView()
                } else if let room = client.room {
                    GroupChat(room: room, faces: faces, client: client, draft: drafts.forRoom(room.id), space: space,
                              configure: { edit(.member($0)) }, editing: editing != nil).id(room.id)
                } else if client.rooms.isEmpty {
                    ContentUnavailableView {
                        Label("还没有群聊", systemImage: "person.3")
                    } description: {
                        Text("选择 2–3 位成员")
                    } actions: {
                        Button("新建群聊") { edit(.manage) }
                    }
                } else {
                    List(client.rooms) { room in
                        Button { client.select(room) } label: {
                            GroupInboxRow(room: room, faces: faces, sessions: client.sessions)
                        }.buttonStyle(.plain).accessibilityIdentifier("groupRow-" + room.id)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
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
                ToolbarItemGroup(placement: .primaryAction) {
                    if client.loaded {
                        if client.room == nil && !client.rooms.isEmpty {
                            Button("新建群聊", systemImage: "plus") { edit(.manage) }
                        } else if let room = client.room {
                            Button("分工", systemImage: "person.text.rectangle") { edit(.roles) }
                                .accessibilityIdentifier("groupRoles")
                                .disabled(client.busy)
                            Button("从已有会话邀请", systemImage: "person.badge.plus") { edit(.invite) }
                                .disabled(client.busy || !room.run.isEmpty)
                            Button("管理群聊", systemImage: "slider.horizontal.3") { edit(.manage) }
                                .disabled(client.busy || !room.run.isEmpty)
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(client.busy)
        .sheet(item: $editing) { mode in
            if mode == .roles, let room = client.room {
                GroupRolesEditor(client: client, room: room, faces: faces, space: space)
                    .presentationDetents([.medium, .large])
            } else {
                GroupEditor(client: client, faces: faces, space: space, mode: mode)
            }
        }
        .task(id: (client.room?.id ?? "") + String(paused)) {
            guard !paused else { return }
            while !Task.isCancelled {
                let before = client.room
                await client.refresh(space.link) { deleted in
                    drafts.remove(deleted.id)
                    for tool in deleted.members { avatars.clear(deleted.avatarKey(tool)) }
                }
                guard !Task.isCancelled else { return }
                if !client.offline && client.loaded {
                    if let room = client.room {
                        if let before, before.id == room.id {
                            for tool in before.members where !room.members.contains(tool) {
                                avatars.clear(before.avatarKey(tool))
                            }
                        }
                        faces.sync(room, space: space)
                    } else {
                        drafts.retain(Set(client.rooms.map(\.id)))
                        for room in client.rooms { faces.sync(room, space: space) }
                    }
                }
                let active = !(client.room?.run ?? "").isEmpty && !client.offline
                try? await Task.sleep(for: .milliseconds(active ? 1000 : 3500))
            }
        }
    }
}

private struct GroupInboxRow: View {
    let room: AgentRoom
    let faces: GroupFaces
    let sessions: [GroupSession]

    private func session(_ tool: String) -> GroupSession? {
        guard let profile = room.profiles[tool] else { return nil }
        return sessions.first(where: profile.matches)
    }

    private func portraitPhase(_ tool: String) -> String {
        let linked = session(tool)
        if room.typing.contains(tool) { return linked?.speakingPhase ?? "working" }
        return linked?.phase ?? "idle"
    }

    private var preview: String {
        guard let post = room.posts.last else {
            return room.members.map { faces.name(room, $0) }.joined(separator: " · ")
        }
        let author = post.author == "human" ? NSLocalizedString("你", comment: "") : faces.name(room, post.author)
        let body = post.kind == "error" ? groupMemberError(post.text) : post.text
        return author + " · " + (body.isEmpty ? NSLocalizedString("附件", comment: "") : body)
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: -11) {
                ForEach(room.members, id: \.self) { tool in
                    GroupPortrait(faces: faces, room: room, tool: tool, size: 32, phase: portraitPhase(tool))
                        .padding(2).background(SidekickStyle.surface, in: Circle())
                        .overlay(Circle().strokeBorder(SidekickStyle.paper, lineWidth: 1.5))
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(verbatim: room.name).font(.headline).lineLimit(1)
                    Spacer()
                    if room.updated > 0 {
                        let date = Date(timeIntervalSince1970: Double(room.updated) / 1000)
                        Text(date, style: Calendar.current.isDateInToday(date) ? .time : .date)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: preview).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
                let prompts = room.members.compactMap { session($0) }.filter { ["approval", "input"].contains($0.state) }
                if !prompts.isEmpty {
                    Text(verbatim: prompts.map { faces.name(room, $0.tool) + " · " + $0.status }.joined(separator: "  "))
                        .font(.caption.weight(.medium)).foregroundStyle(SidekickStyle.approval)
                } else if !room.run.isEmpty || !groupStageName(room.stage).isEmpty {
                    Text(groupStageName(room.stage)).font(.caption).foregroundStyle(SidekickStyle.accent)
                }
            }
        }.padding(.vertical, 8).contentShape(Rectangle())
    }
}
