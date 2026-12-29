import SwiftUI

enum GroupEditing: Identifiable, Equatable {
    case manage, roles, invite, member(String)

    var id: String {
        switch self {
        case .manage: "manage"
        case .invite: "invite"
        case .roles: "roles"
        case let .member(tool): tool
        }
    }
}

private struct AvatarChoice {
    let conversation: String
    let identity: AgentIdentity?
}

struct GroupEditor: View {
    let client: GroupClient
    let faces: GroupFaces
    let space: GroupHost
    let mode: GroupEditing
    @Environment(\.dismiss) private var dismiss
    @State private var settings: GroupSettings
    @State private var deleting = false
    @State private var request = UUID().uuidString
    @State private var inviting = false
    @State private var member: GroupEditorTarget?
    @State private var avatar: GroupEditorTarget?
    @State private var choices: [String: AvatarChoice] = [:]

    init(client: GroupClient, faces: GroupFaces, space: GroupHost, mode: GroupEditing) {
        self.client = client
        self.faces = faces
        self.space = space
        self.mode = mode
        _settings = State(initialValue: GroupSettings(client.room))
        if case let .member(tool) = mode { _member = State(initialValue: GroupEditorTarget(id: tool)) }
    }

    private var tools: [String] {
        client.available + (client.room?.members ?? []).filter { !client.available.contains($0) }
    }

    private var sessions: [GroupSession] { client.sessions.filter { client.available.contains($0.tool) } }

    private func identity(_ tool: String) -> AgentIdentity? {
        let profile = settings.profile(tool)
        if let choice = choices[tool], choice.conversation == profile.conversation { return choice.identity }
        let source = faces.owner(room: client.room?.id ?? request, profile: profile)
        return source.store.getOrNull(source.key, tool: tool)
    }

    private func save(_ draft: GroupSettings, deleting: Bool = false) {
        let before = client.room
        var body = draft.command(room: before, request: request)
        if deleting { body["action"] = "delete" }
        Task {
            guard await client.submit(space.link, body) else { return }
            if let before {
                for tool in before.members where client.room?.members.contains(tool) != true {
                    faces.group.clear(before.avatarKey(tool))
                }
            }
            if let next = client.room {
                for tool in next.members {
                    guard let choice = choices[tool],
                          choice.conversation == (next.profiles[tool]?.conversation ?? "") else { continue }
                    let owner = faces.owner(next, tool)
                    if let item = choice.identity { owner.store.save(owner.key, item) }
                    else { owner.store.clear(owner.key) }
                }
                faces.sync(next, space: space)
            }
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            if mode == .invite {
                GroupInvites(sessions: sessions, faces: faces, original: settings, client: client) { result in
                    if result == settings { dismiss() }
                    else { save(result) }
                }
            } else {
                form
            }
        }
        .disabled(client.busy)
        .interactiveDismissDisabled(client.busy)
        .sheet(isPresented: $inviting) {
            NavigationStack {
                GroupInvites(sessions: sessions, faces: faces, original: settings, client: client) {
                    settings = $0
                    inviting = false
                }
            }
        }
        .sheet(item: $member) { target in
            GroupMemberEditor(original: settings, tool: target.id, sessions: sessions, faces: faces) { settings = $0 }
        }
        .sheet(item: $avatar) { target in
            let profile = settings.profile(target.id)
            let owner = faces.owner(room: client.room?.id ?? request, profile: profile)
            AgentAvatarEditor(store: owner.store, sessionKey: owner.key, tool: target.id,
                              initial: identity(target.id)) { item in
                choices[target.id] = AvatarChoice(conversation: profile.conversation, identity: item)
            }
        }
    }

    private var form: some View {
        Form {
            HStack {
                TextField("群聊名称", text: $settings.name)
                HStack(spacing: -8) {
                    ForEach(settings.members, id: \.self) { tool in
                        AgentIconOrAvatar(tool: tool, identity: identity(tool), iconSize: 22, avatarSize: 28, phase: "still")
                            .frame(width: 30, height: 30).background(SidekickStyle.surface, in: Circle())
                    }
                }
            }
            Section("选择 2–3 位成员") {
                Button("从已有会话邀请", systemImage: "person.badge.plus") { inviting = true }
                ForEach(tools, id: \.self) { tool in row(tool) }
                if client.available.count < 2 { Text("工作站上至少需要两种可用工具（Codex、Claude、Pi）。") }
            }
            Text("未关联的成员首次接到任务时会自动创建工作会话，使用工作站的默认目录和权限。")
            Text("群内消息和附件对已配对设备可见。发言成员的模型服务商会收到近期群消息和本轮可解析的附件内容。")
            if client.room != nil {
                Text("新成员也能看到保留的群记录。")
                Button("删除群聊", role: .destructive) { deleting = true }
                    .confirmationDialog("删除群聊", isPresented: $deleting) {
                        Button("删除群聊", role: .destructive) { save(settings, deleting: true) }
                    } message: { Text("删除后，所有已配对设备都将失去该群的消息记录。") }
            }
            if client.failed { Text("操作未确认，请先核对群记录再重试。").foregroundStyle(.red) }
        }
        .navigationTitle(client.room == nil ? NSLocalizedString("新建群聊", comment: "") : NSLocalizedString("管理群聊", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(client.room == nil ? NSLocalizedString("创建群聊", comment: "") : NSLocalizedString("保存群聊", comment: "")) {
                    save(settings)
                }.disabled(!settings.valid)
            }
        }
    }

    private func row(_ tool: String) -> some View {
        let active = settings.members.contains(tool)
        let profile = settings.profile(tool)
        let session = sessions.first(where: profile.matches)
        return HStack(spacing: 10) {
            Button {
                if active { avatar = GroupEditorTarget(id: tool) }
                else { settings.members.append(tool) }
            } label: {
                AgentIconOrAvatar(tool: tool, identity: identity(tool), iconSize: 32, avatarSize: 42, phase: "still")
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .bottomTrailing) {
                        if active { Image(systemName: "pencil.circle.fill").background(SidekickStyle.surface, in: Circle()) }
                    }
            }
            .accessibilityLabel("avatar.sheet_title")
            Button {
                if active { settings.members.removeAll { $0 == tool } }
                else { settings.members.append(tool) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: profile.name.isEmpty ? tool.capitalized : profile.name + " · " + tool.capitalized)
                            .foregroundStyle(.primary).lineLimit(1)
                        if active && !profile.role.isEmpty {
                            Text(verbatim: profile.role).font(.caption).lineLimit(1).foregroundStyle(SidekickStyle.accent)
                        }
                        if active && profile.bound {
                            Text(session?.title ?? NSLocalizedString("原会话离线", comment: "")).lineLimit(1)
                                .font(.caption).foregroundStyle(.secondary)
                        } else if active && !profile.model.isEmpty {
                            Text(verbatim: profile.model).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: active ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(active ? SidekickStyle.accent : Color.secondary)
                }.contentShape(Rectangle())
            }
            .accessibilityAddTraits(active ? .isSelected : [])
            if active {
                Button("成员设置", systemImage: "slider.horizontal.3") { member = GroupEditorTarget(id: tool) }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
        }.buttonStyle(.borderless)
    }
}

private struct GroupMemberEditor: View {
    let original: GroupSettings
    let tool: String
    let sessions: [GroupSession]
    let faces: GroupFaces
    let apply: (GroupSettings) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var profile: GroupProfile
    @State private var inviting = false

    init(original: GroupSettings, tool: String, sessions: [GroupSession], faces: GroupFaces,
         apply: @escaping (GroupSettings) -> Void) {
        self.original = original
        self.tool = tool
        self.sessions = sessions.filter { $0.tool == tool }
        self.faces = faces
        self.apply = apply
        _profile = State(initialValue: original.profile(tool))
    }

    private var draft: GroupSettings {
        var value = original
        value.profiles[tool] = profile
        return value
    }

    private var duplicate: Bool {
        !profile.name.isEmpty && original.members.contains {
            $0 != tool && original.profile($0).name.lowercased() == profile.name.lowercased()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(tool.capitalized) {
                    TextField("群昵称", text: $profile.name)
                    GroupRoleField(role: $profile.role)
                    if duplicate { Text("这个群昵称已被使用。").foregroundStyle(.red) }
                    if !profile.valid { Text("请检查群昵称、职责长度和模型 ID。").foregroundStyle(.red) }
                }
                Section("关联已有会话") {
                    if profile.bound {
                        if let session = sessions.first(where: profile.matches) {
                            GroupSessionLabel(session: session, faces: faces)
                        } else { Text("原会话离线") }
                        Button("解除关联", role: .destructive) { profile.bind(nil) }
                    }
                    Button("从已有会话邀请", systemImage: "person.badge.plus") { inviting = true }
                    Text("关联会话会沿用原有历史、工作目录、模型和权限。最终答复会公开给全群。")
                }
                if !profile.bound {
                    Section("模型") {
                        TextField("模型 ID（默认留空）", text: $profile.model)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        let models = Set(sessions.flatMap { $0.models + [$0.model] }).subtracting([""]).sorted()
                        ForEach(models, id: \.self) { model in
                            Button { profile.model = model } label: {
                                HStack {
                                    Text(verbatim: model)
                                    if model == profile.model { Spacer(); Image(systemName: "checkmark") }
                                }
                            }
                        }
                        Text("未关联的成员首次接到任务时会自动创建工作会话，使用工作站的默认目录和权限。")
                    }
                }
            }
            .navigationTitle("成员设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { apply(draft); dismiss() }.disabled(!profile.valid || duplicate)
                }
            }
            .sheet(isPresented: $inviting) {
                NavigationStack {
                    GroupInvites(sessions: sessions, faces: faces, original: draft, client: nil) {
                        profile = $0.profile(tool)
                        inviting = false
                    }
                }
            }
        }
    }
}

private struct GroupSessionLabel: View {
    let session: GroupSession
    let faces: GroupFaces

    var body: some View {
        HStack {
            AgentIconOrAvatar(tool: session.tool, identity: faces.station.getOrNull(session.avatarKey, tool: session.tool),
                              iconSize: 32, avatarSize: 40, phase: session.phase, badge: true)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: session.title.isEmpty ? session.tool.capitalized : session.title)
                    .font(.headline).lineLimit(2)
                Text(verbatim: [session.tool.capitalized, session.model, session.status].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if !session.cwd.isEmpty {
                    Text(verbatim: session.cwd).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct GroupInvites: View {
    let sessions: [GroupSession]
    let faces: GroupFaces
    let original: GroupSettings
    let client: GroupClient?
    let apply: (GroupSettings) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var changes: GroupSettings?
    @State private var replacing: GroupSession?

    private var draft: GroupSettings { changes ?? original }

    private func toggle(_ session: GroupSession) {
        var next = draft
        let tool = session.tool
        let member = next.profile(tool)
        if next.members.contains(tool) && member.matches(session) {
            if original.profile(tool).matches(session) {
                next.profiles[tool]?.bind(nil)
            } else {
                if !original.members.contains(tool) { next.members.removeAll { $0 == tool } }
                next.profiles[tool] = original.profiles[tool]
            }
        } else if next.members.contains(tool) && (member.bound || !member.model.isEmpty) {
            replacing = session
            return
        } else {
            next.invite(session)
        }
        changes = next
    }

    var body: some View {
        let visible = sessions.filter { $0.matches(query) }
        List {
            if visible.isEmpty {
                if sessions.isEmpty { Text("暂无可邀请的工作会话。") }
                else { Text("未找到匹配的会话。") }
            }
            ForEach(visible) { session in
                let selected = draft.profile(session.tool).matches(session) && draft.members.contains(session.tool)
                Button { toggle(session) } label: {
                    HStack {
                        GroupSessionLabel(session: session, faces: faces)
                        Spacer()
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? SidekickStyle.accent : Color.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("groupInvite-" + session.id)
            }
            Text("关联会话会沿用原有历史、工作目录、模型和权限。最终答复会公开给全群。")
                .font(.footnote).foregroundStyle(.secondary)
            if client?.failed == true { Text("操作未确认，请先核对群记录再重试。").foregroundStyle(.red) }
        }
        .navigationTitle("从已有会话邀请").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索标题、工具或工作目录")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("完成") { apply(draft) } }
        }
        .confirmationDialog("更换关联会话？", isPresented: Binding(get: { replacing != nil },
            set: { if !$0 { replacing = nil } }), presenting: replacing) { session in
            Button("更换会话") {
                var next = draft
                next.invite(session)
                changes = next
            }
        } message: { session in
            Text(verbatim: [session.tool.capitalized, session.title, session.cwd].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }
}

private struct GroupRoleField: View {
    @Binding var role: String

    var body: some View {
        HStack {
            TextField("职责", text: $role)
            Menu {
                Button("审批者") { role = NSLocalizedString("审批者", comment: "") }
                Button("执行者") { role = NSLocalizedString("执行者", comment: "") }
                Button("产品经理") { role = NSLocalizedString("产品经理", comment: "") }
                if !role.isEmpty {
                    Divider()
                    Button("清除职责", role: .destructive) { role = "" }
                }
            } label: {
                Image(systemName: "chevron.up.chevron.down").frame(width: 44, height: 44)
            }
            .accessibilityLabel("选择职责")
        }
        if role.utf8.count > 512 || role.rangeOfCharacter(from: .controlCharacters) != nil {
            Text("职责不能换行，最多 512 字节。").font(.footnote).foregroundStyle(.red)
        }
    }
}

struct GroupRolesEditor: View {
    let client: GroupClient
    let room: AgentRoom
    let faces: GroupFaces
    let space: GroupHost
    @Environment(\.dismiss) private var dismiss
    @State private var base: AgentRoom
    @State private var edits: [String: String] = [:]
    @State private var latest: AgentRoom?
    @State private var checking = false

    init(client: GroupClient, room: AgentRoom, faces: GroupFaces, space: GroupHost) {
        self.client = client
        self.room = room
        self.faces = faces
        self.space = space
        _base = State(initialValue: room)
    }

    private var busy: Bool { client.busy || checking }

    private func save() {
        guard !busy, latest == nil, let command = base.rolesCommand(edits) else { return }
        checking = true
        Task {
            defer { checking = false }
            if await client.submit(space.link, command) {
                dismiss()
            } else {
                await client.refresh(space.link)
                if let next = client.room, next.id == base.id, next.revision != base.revision { latest = next }
                if client.room == nil { dismiss() }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(base.members, id: \.self) { tool in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                GroupPortrait(faces: faces, room: base, tool: tool, size: 26)
                                Text(verbatim: faces.name(base, tool)).font(.headline)
                            }
                            GroupRoleField(role: Binding(get: { edits[tool] ?? base.profiles[tool]?.role ?? "" },
                                                         set: { edits[tool] = $0 }))
                                .accessibilityIdentifier("groupRole-" + tool)
                            if let latest, latest.profiles[tool]?.role != base.profiles[tool]?.role {
                                LabeledContent("工作站当前职责", value: latest.profiles[tool]?.role ?? "—")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("分工只调整成员职责，不改变会话权限，也不会撤销已完成的操作。")
                }
                if let next = latest {
                    Section {
                        Text("群聊已有更新，请核对后重新保存。")
                        Button("按最新分工重新编辑") {
                            edits = edits.filter { tool, role in
                                next.members.contains(tool) && (base.profiles[tool]?.role ?? "") != role
                            }
                            base = next
                            latest = nil
                            client.failed = false
                        }
                    }
                } else if client.failed {
                    Text("操作未确认，请先核对群记录再重试。").foregroundStyle(.red)
                }
            }
            .navigationTitle("分工").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(latest != nil || base.rolesCommand(edits) == nil)
                        .accessibilityIdentifier("saveGroupRoles")
                }
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }
}
