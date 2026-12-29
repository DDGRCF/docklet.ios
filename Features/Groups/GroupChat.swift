import SwiftUI

struct GroupChat: View {
    @Environment(PreviewRouter.self) private var previews
    let room: AgentRoom
    let faces: GroupFaces
    let client: GroupClient
    let draft: GroupDraftState
    let space: GroupHost
    let configure: (String) -> Void
    let editing: Bool
    @State private var cache = MediaCache()
    @State private var reactions = GroupReactions()
    @AppStorage(D3Engine.key) private var reactionsEnabled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editor: GroupEditorTarget?
    @State private var replyAction: GroupReplyAction?
    @State private var followBottom = true
    @State private var unseen = false
    @State private var locating: String?
    @State private var highlight: Int?
    @State private var unavailable = false
    @Environment(\.scenePhase) private var phase

    private var visible: Bool {
        phase == .active && !previews.isPresenting && !space.linkedChat && !editing && editor == nil && space.link != nil
    }

    private func session(_ tool: String) -> GroupSession? {
        guard let profile = room.profiles[tool] else { return nil }
        return client.sessions.first(where: profile.matches)
    }

    private func jump(_ tool: String) {
        guard !client.busy, room.members.contains(tool), locating == nil else { return }
        locating = tool
    }

    private func open(_ tool: String) async -> Bool {
        do {
            guard let link = space.link, let target = try await client.resolve(link, tool: tool) else { return false }
            guard space.link === link else { return false }
            return try await space.open(target) {
                phase == .active && client.room?.id == room.id && client.room?.profiles[tool]?.matches(target) == true
            }
        } catch { return false }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ForEach(room.members, id: \.self) { tool in
                    Button { editor = GroupEditorTarget(id: tool) } label: {
                        GroupPortrait(faces: faces, room: room, tool: tool, size: 60, phase: "idle", controller: reactions.controller(tool))
                    }.buttonStyle(.plain)
                }
            }
            Text(room.members.map { faces.name(room, $0) }.joined(separator: " · ")).font(.headline)
            Text("发条消息，和大家聊聊。").font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    private func typing(_ tool: String) -> some View {
        let current = session(tool)
        let reported = current.flatMap { $0.awaitingUser || $0.state == "working" ? $0.status : nil }
        let message = room.stage == "review" ? NSLocalizedString("在看大家发言…", comment: "") : NSLocalizedString("思考中…", comment: "")
        return Button { jump(tool) } label: {
            HStack(spacing: 9) {
                GroupPortrait(faces: faces, room: room, tool: tool, size: 34, phase: current?.speakingPhase ?? "working",
                              controller: reactions.controller(tool))
                HStack(spacing: 8) {
                    Text(verbatim: faces.name(room, tool) + " · " + (reported ?? message))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    ProgressView().controlSize(.mini)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(SidekickStyle.surface, in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(SidekickStyle.rule, lineWidth: 0.5))
            }
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var posts: some View {
        let list = room.posts
        let active = room.typing
        let names = faces.names(room)
        let topics = list.filter { $0.kind == "question" && !$0.names.isEmpty }.reduce(into: [Int: [String: String]]()) {
            $0[$1.id] = $1.names
        }
        let last = list.reduce(into: [String: Int]()) { $0[$1.author] = $1.id }
        ForEach(list) { post in
            let roster = topics[post.topic] ?? names
            VStack(alignment: .leading, spacing: 6) {
                if post.kind != "question" && post.topic > 0 &&
                    list.contains(where: { $0.continues > 0 && $0.id > post.topic && $0.id < post.id }) {
                    Text("补充前的答复").font(.caption).foregroundStyle(.secondary)
                }
                GroupPostView(post: post, room: room, faces: faces, cache: cache, space: space,
                              reactions: reactions, tags: GroupMentions(roster), linked: session(post.author) != nil,
                              live: !active.contains(post.author) && last[post.author] == post.id,
                              configurable: room.run.isEmpty && !client.busy,
                              configure: configure, jump: jump, edit: { editor = GroupEditorTarget(id: $0) }) {
                    replyAction = $0
                }
                if room.run.isEmpty && room.stage == "idle" &&
                    post.kind == "question" && post.id == list.last?.id {
                    Text("本轮无人回复").font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .background(highlight == post.id ? SidekickStyle.accent.opacity(0.1) : .clear, in: .rect(cornerRadius: 12))
            .id(post.id)
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if room.posts.isEmpty { empty }
                    posts
                    ForEach(room.typing, id: \.self) { tool in typing(tool) }
                    if room.stage == "updating" || (room.stage != "idle" && room.run.isEmpty) {
                        Text(groupStageName(room.stage)).font(.footnote).foregroundStyle(.secondary)
                        if room.stage == "stopped" && room.profiles.values.contains(where: \.bound) {
                            Text("已投递的任务请在原会话中停止。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom-anchor")
                        .onScrollVisibilityChange { visible in
                            followBottom = visible
                            if visible { unseen = false }
                        }
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: SidekickStyle.readingWidth)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(followBottom ? .bottom : nil, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: room.posts.last?.id, initial: true) { old, last in
                if let last, old != last, last > (old ?? 0) {
                    for post in room.posts where post.id > (old ?? 0) && room.members.contains(post.author) && post.kind != "error"
                        && room.profiles[post.author]?.bound != true {
                        faces.group.learn(room.avatarKey(post.author), tool: post.author, action: "group")
                    }
                }
                if followBottom || old == last { scroll.scrollTo("bottom-anchor", anchor: .bottom) }
                else if old != last { unseen = true }
            }
            .onChange(of: room.typing) {
                if followBottom { scroll.scrollTo("bottom-anchor", anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !followBottom {
                    Button {
                        unseen = false
                        followBottom = true
                        withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo("bottom-anchor", anchor: .bottom) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down")
                            if unseen { Text("新消息").font(.caption.weight(.medium)) }
                        }
                        .padding(.horizontal, unseen ? 14 : 0)
                        .frame(minWidth: 44, minHeight: 44)
                        .glassEffect(.regular.interactive(), in: Capsule())
                    }.buttonStyle(.plain).padding(.bottom, 12).accessibilityLabel("回到最新")
                }
            }
            .task(id: locating) {
                guard let tool = locating else { return }
                defer { locating = nil }
                if await open(tool) || Task.isCancelled { return }
                if let post = client.room?.posts.last(where: { $0.author == tool && $0.kind != "error" }) {
                    highlight = post.id
                } else { unavailable = true }
            }
            .onChange(of: highlight) {
                if let highlight { withAnimation { scroll.scrollTo(highlight, anchor: .center) } }
            }
            .task(id: highlight) {
                guard highlight != nil else { return }
                do { try await Task.sleep(for: .milliseconds(1250)); highlight = nil } catch {}
            }
            .alert("暂时无法进入原会话。", isPresented: $unavailable) {}
        }
        .onChange(of: room.members) { editor = nil; reactions.clear() }
        .onChange(of: [reactionsEnabled, reduceMotion]) { reactions.clear() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            reactions.clear()
        }
        .onChange(of: room.revision) { reactions.observe(room, faces: faces, sessions: client.sessions) }
        .onChange(of: client.sessions) { reactions.observe(room, faces: faces, sessions: client.sessions) }
        .onChange(of: visible, initial: true) { reactions.setVisible(visible) }
        .onDisappear { reactions.setVisible(false) }
        .sheet(item: $editor) { target in
            let owner = faces.owner(room, target.id)
            AgentAvatarEditor(store: owner.store, sessionKey: owner.key, tool: target.id)
        }
        GroupComposer(room: room, faces: faces, names: faces.names(room), reactions: reactions,
                      client: client, space: space, draft: draft, replyAction: replyAction) { id in
            if room.posts.contains(where: { $0.id == id }) { highlight = id }
        }
    }
}

func groupMemberError(_ code: String) -> String {
    switch code {
    case "timeout", "session_timeout": NSLocalizedString("等待回答超时", comment: "")
    case "profile_rejected": NSLocalizedString("未能更新成员资料。", comment: "")
    case "session_start", "session_workspace", "session_model": NSLocalizedString("无法创建工作会话，请检查模型和工作目录。", comment: "")
    case "session_busy": NSLocalizedString("原会话正在处理其他任务。", comment: "")
    case "session_missing", "session_changed": NSLocalizedString("原会话已离线或切换，请重新关联。", comment: "")
    case "member_unavailable": NSLocalizedString("成员暂不可用。", comment: "")
    case "input_limit": NSLocalizedString("输入内容过长，请减少文字或附件。", comment: "")
    default: NSLocalizedString("未收到有效回答", comment: "")
    }
}

private struct GroupPostView: View {
    let post: GroupMessage
    let room: AgentRoom
    let faces: GroupFaces
    let cache: MediaCache
    let space: GroupHost
    let reactions: GroupReactions
    let tags: GroupMentions
    let linked, live, configurable: Bool
    let configure: (String) -> Void
    let jump: (String) -> Void
    let edit: (String) -> Void
    let reply: (GroupReplyAction) -> Void
    @State private var linkKey = UUID().uuidString.lowercased()

    // 只将本次视图生成的标记路由到工作会话，不执行回复内伪造的成员链接。
    private func decorate(_ source: AttributedString) -> AttributedString {
        var value = source
        let text = String(value.characters)
        for mark in tags.ranges(text) where tags.names[mark.tool] != nil && room.members.contains(mark.tool) {
            guard let range = Range<AttributedString.Index>(mark.range, in: value) else { continue }
            value[range].link = URL(string: "docklet-member://\(linkKey)/\(mark.tool)")
            value[range].foregroundColor = SidekickStyle.accent
            value[range].backgroundColor = SidekickStyle.accent.opacity(0.08)
        }
        return value
    }

    private var question: some View {
        let manual = tags.ranges(post.text).map(\.tool)
        let prefix = post.mentions.filter { !manual.contains($0) }.map(tags.tag)
        let text = (prefix + [post.text]).filter { !$0.isEmpty }.joined(separator: " ")
        return VStack(alignment: .trailing, spacing: 8) {
            ForEach(post.attachments) { file in
                GroupAttachment(file: file, cache: cache, channel: { space.link })
            }
            if !text.isEmpty {
                Text(decorate(AttributedString(text))).textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(SidekickStyle.prompt, in: .rect(cornerRadius: 21))
            }
        }
        .padding(.leading, 44).frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var answer: some View {
        let member = room.members.contains(post.author)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Button { edit(post.author) } label: {
                    GroupPortrait(faces: faces, room: room, tool: post.author, size: 32, phase: live ? "idle" : "still",
                                  controller: live ? reactions.controller(post.author) : nil)
                }.buttonStyle(.plain).disabled(!member)
                Button {
                    if linked { jump(post.author) }
                    else if configurable { configure(post.author) }
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: tags.names[post.author] ?? faces.name(room, post.author))
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                        if linked { Image(systemName: "arrow.up.forward").font(.caption) }
                    }.frame(minHeight: 44)
                }
                .buttonStyle(.plain).disabled(!member || (!linked && !configurable))
                .contextMenu {
                    if configurable { Button("成员设置", systemImage: "slider.horizontal.3") { configure(post.author) } }
                }
                if post.kind == "review" || post.kind == "summary" {
                    Text("接话").font(.caption2.weight(.medium)).foregroundStyle(SidekickStyle.accent)
                }
            }
            if post.kind == "error" {
                Text(groupMemberError(post.text)).foregroundStyle(.red)
            } else {
                ReplyProse(source: post.text, decorate: decorate)
            }
            HStack(spacing: 12) {
                if post.kind != "error" && !post.text.isEmpty {
                    Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = post.text }
                    Button("引用", systemImage: "quote.opening") {
                        reply(.quote(post, author: tags.names[post.author] ?? faces.name(room, post.author)))
                    }
                }
                if member { Button("点名", systemImage: "at") { reply(.mention(post.author)) } }
            }
            .font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
            .controlSize(.large).frame(minHeight: 44)
        }
    }

    var body: some View {
        Group {
            if post.kind == "question" {
                question.contextMenu {
                    if !post.text.isEmpty {
                        Button("引用", systemImage: "quote.opening") {
                            reply(.quote(post, author: NSLocalizedString("你", comment: "")))
                        }
                        Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = post.text }
                    }
                }
            } else { answer }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "docklet-member" else {
                return WorkspaceLink.external(url) ? .systemAction : .discarded
            }
            let tool = url.lastPathComponent
            guard url.host == linkKey, room.members.contains(tool) else { return .discarded }
            jump(tool)
            return .handled
        })
    }
}
