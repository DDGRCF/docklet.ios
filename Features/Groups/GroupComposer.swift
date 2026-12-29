import SwiftUI

struct GroupReplyAction: Identifiable {
    enum Content { case mention(String), quote(GroupQuote) }
    let id = UUID()
    let content: Content

    static func mention(_ member: String) -> Self { Self(content: .mention(member)) }
    static func quote(_ post: GroupMessage, author: String) -> Self {
        Self(content: .quote(GroupQuote(id: post.id, author: author, text: post.text)))
    }
}

/// 草稿按工作站窗口和群隔离，返回群目录时保留，退出工作站后释放文件。
@MainActor final class GroupDrafts {
    private var items: [String: GroupDraftState] = [:]

    func forRoom(_ id: String) -> GroupDraftState {
        if let draft = items[id] { return draft }
        let draft = GroupDraftState()
        items[id] = draft
        return draft
    }

    func remove(_ id: String) { items[id] = nil }
    func retain(_ ids: Set<String>) { items = items.filter { ids.contains($0.key) } }
}

@MainActor @Observable final class GroupDraftState {
    var files: [PreviewFile] = [] {
        didSet {
            media.retain(files.map(\.id))
            requestID = UUID().uuidString
        }
    }
    let media = GroupMedia()
    var text = "" { didSet { if oldValue != text { requestID = UUID().uuidString } } }
    var cursor = 0
    var discuss = true { didSet { requestID = UUID().uuidString } }
    var quote: GroupQuote? { didSet { requestID = UUID().uuidString } }
    var references: [GroupSession] = [] { didSet { requestID = UUID().uuidString } }
    private(set) var requestID = UUID().uuidString

    func acknowledge(_ request: String) {
        guard requestID == request else { return }
        files = []
        references = []
        quote = nil
        text = ""
        cursor = 0
    }

    func insert(_ value: String, replacing query: Range<String.Index>?) {
        let point = Range(NSRange(location: max(0, cursor), length: 0), in: text)?.lowerBound ?? text.endIndex
        let range = query ?? point..<point
        var insertion = value
        if !value.isEmpty, range.lowerBound > text.startIndex, !text[text.index(before: range.lowerBound)].isWhitespace {
            insertion = " " + value
        }
        let next = text[..<range.lowerBound].utf16.count + insertion.utf16.count
        text.replaceSubrange(range, with: insertion)
        cursor = next
    }
}

struct GroupComposer: View {
    let room: AgentRoom
    let faces: GroupFaces
    let names: [String: String]
    let reactions: GroupReactions
    @Environment(\.scenePhase) private var phase
    let client: GroupClient
    let space: GroupHost
    @Bindable var draft: GroupDraftState
    let replyAction: GroupReplyAction?
    let locate: (Int) -> Void
    @Environment(PreviewRouter.self) private var previews
    @State private var submitting: Task<Void, Never>?
    @State private var focused = false
    @State private var files: [String] = []
    @State private var loadedQuery: FileQuery?

    private var tags: GroupMentions { GroupMentions(names) }
    private var targets: [String]? { room.targets(draft.text, names: names) }
    private var payload: String {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft.quote?.quoting(text) ?? text
    }

    private var query: Range<String.Index>? {
        guard focused, draft.cursor >= 0, draft.cursor <= draft.text.utf16.count,
              let range = Range(NSRange(location: draft.cursor, length: 0), in: draft.text) else { return nil }
        return tags.query(in: draft.text, cursor: range.lowerBound)
    }
    private var term: String? { query.map { String(draft.text[$0].dropFirst()) } }
    private var external: [GroupSession] { room.externalSessions(client.sessions) }
    private var hasStrip: Bool { draft.quote != nil || !draft.files.isEmpty || !draft.references.isEmpty }
    private var hasDraft: Bool { !payload.isEmpty || !draft.files.isEmpty }
    private var ready: Bool {
        !client.offline && space.link != nil && targets != nil && payload.utf8.count <= 8192 && hasDraft &&
            draft.references.allSatisfy { $0.isPresent(in: external) }
    }

    private struct FileQuery: Equatable {
        let session, cwd, term: String
    }
    private var fileQuery: FileQuery? {
        guard let term, let session = room.fileSource(client.sessions) else { return nil }
        return FileQuery(session: session.id, cwd: session.cwd, term: term)
    }

    private func findFiles() async {
        files = []
        loadedQuery = nil
        guard let key = fileQuery, let link = space.link else { return }
        do {
            try await Task.sleep(for: .milliseconds(150))
            let result = try await link.call("list_files", ["session_id": key.session, "cwd": key.cwd,
                                             "query": key.term, "limit": 6], "files")
            guard !Task.isCancelled, key == fileQuery, space.link === link else { return }
            var seen = Set<String>()
            files = result.rows("files").map { $0.string("rel_path") }.filter {
                !$0.isEmpty && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") &&
                    !$0.contains(where: \.isNewline) && seen.insert($0).inserted
            }
            loadedQuery = key
        } catch {}
    }

    private func send() {
        let request = draft.requestID
        guard !client.busy, submitting == nil, ready, let targets,
              let command = client.sendCommand(room, request: request, text: payload, targets: targets,
                                               discuss: draft.discuss, names: names, references: draft.references) else { return }
        let attachments = draft.files
        let epoch = reactions.epoch
        submitting = Task {
            defer { submitting = nil }
            let sent: Bool
            if attachments.isEmpty {
                sent = await client.submit(space.link, command)
            } else {
                sent = await client.submit(space.link, command) { link in
                    try await draft.media.upload(attachments, room: room.id, link: link) { space.link }
                }
            }
            if sent {
                if let current = client.room, phase == .active, !space.linkedChat, reactions.epoch == epoch {
                    reactions.sent(previous: room, current: current, command: command, faces: faces, sessions: client.sessions)
                }
                draft.acknowledge(request)
            } else if client.invalidateReceipts { draft.media.reset() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasStrip { strip.disabled(client.busy) }
            ComposerRows(expanded: focused || !draft.text.isEmpty || hasStrip) {
                GroupFilePicker(files: $draft.files).disabled(client.busy)
            } field: {
                field
            } tools: {
                mentionButton
                if let term { candidates(term) }
                else { options }
            } trailing: {
                trailing
            }
        }
        .padding(8)
        .modifier(ComposerSurface(focused: focused))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: SidekickStyle.readingWidth).frame(maxWidth: .infinity)
        .background(SidekickStyle.paper)
        .task(id: fileQuery) { await findFiles() }
        .onChange(of: room.revision, initial: true) {
            if !client.busy, let post = room.acknowledged(draft.requestID) {
                draft.acknowledge(post.request)
                client.failed = false
            }
        }
        .onChange(of: draft.text) { old, next in
            guard focused, let targets else { return }
            for tool in targets.isEmpty ? room.members : targets {
                reactions.controller(tool)?.onType(delta: next.count - old.count, text: next, cursor: draft.cursor)
            }
        }
        .onChange(of: replyAction?.id) {
            guard let replyAction, !client.busy else { return }
            switch replyAction.content {
            case let .mention(tool):
                guard room.members.contains(tool) else { return }
                draft.insert(tags.tag(tool) + " ", replacing: query)
            case let .quote(quote):
                draft.quote = quote
            }
            focused = true
        }
    }

    private var field: some View {
        GroupDraftField(text: $draft.text, cursor: $draft.cursor, focused: $focused, names: names, enabled: !client.busy)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .leading) {
                if draft.text.isEmpty {
                    Text("发消息，或 @ 成员").lineLimit(1).foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
    }

    private var strip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let quote = draft.quote {
                        token {
                            Button {
                                previews.show(quote.author) {
                                    QuotePreview(text: quote.text, canLocate: room.posts.contains { $0.id == quote.id },
                                                 locate: { locate(quote.id) }) { excerpt in
                                        guard draft.quote?.id == quote.id, draft.quote?.text == quote.text else { return }
                                        draft.quote = GroupQuote(id: quote.id, author: quote.author, text: excerpt)
                                    }
                                }
                            } label: {
                                Label(quote.text, systemImage: "quote.opening").font(.footnote)
                                    .lineLimit(1).frame(maxWidth: 250)
                            }
                        } remove: { draft.quote = nil }
                        .id("quote")
                    }
                    ForEach(draft.references) { ref in
                        token {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(verbatim: ref.title.isEmpty ? ref.tool.capitalized : ref.title).lineLimit(1)
                                    if ref.isPresent(in: external) { Text("只读引用").foregroundStyle(.secondary) }
                                    else { Text("原会话离线").foregroundStyle(.red) }
                                }.font(.caption).frame(maxWidth: 155, alignment: .leading)
                            } icon: { AgentIcon(tool: ref.tool, size: 18) }
                        } remove: { draft.references.removeAll { $0.id == ref.id } }
                    }
                    ForEach(draft.files) { file in
                        token {
                            Button { previews.open(file) } label: {
                                AttachmentLabel(name: file.name, size: file.size, thumbnail: nil)
                                    .frame(maxWidth: 168)
                            }
                            if draft.media.activeFile == file.id {
                                ProgressView(value: draft.media.progress).progressViewStyle(.circular)
                            }
                        } remove: { draft.files.removeAll { $0.id == file.id } }
                    }
                }
            }
            .onChange(of: draft.quote?.id) { if draft.quote != nil { reader.scrollTo("quote", anchor: .leading) } }
        }
    }

    private func token<Content: View>(@ViewBuilder _ label: () -> Content, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            label()
            Button("移除", systemImage: "xmark.circle.fill", action: remove)
                .labelStyle(.iconOnly).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain).padding(.leading, 10)
        .background(SidekickStyle.prompt, in: .rect(cornerRadius: 12))
    }

    private var mentionButton: some View {
        Button {
            if let query { draft.insert("", replacing: query) }
            else { draft.insert("@", replacing: nil) }
            focused = true
        } label: {
            Image(systemName: "at").font(.system(size: 19, weight: .medium))
                .foregroundStyle(query != nil ? SidekickStyle.accent : Color.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("选择发言成员").disabled(client.busy)
    }

    private func candidates(_ phrase: String) -> some View {
        let members = room.members.filter { tool in
            phrase.isEmpty || tool.localizedCaseInsensitiveContains(phrase) || tags.tag(tool).localizedCaseInsensitiveContains(phrase)
        }
        let paths = loadedQuery == fileQuery ? files : []
        let sessions = external.filter { session in
            draft.references.count < 3 && session.matches(phrase) && !draft.references.contains { $0.id == session.id }
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(members, id: \.self) { tool in
                    Button {
                        draft.insert(tags.tag(tool) + " ", replacing: query)
                    } label: {
                        GroupPortrait(faces: faces, room: room, tool: tool, size: 22)
                        Text(verbatim: names[tool] ?? tool.capitalized)
                    }
                }
                ForEach(paths, id: \.self) { path in
                    Button {
                        let value = path.contains("/") || path.contains(".") ? path : "./" + path
                        draft.insert("@" + value + " ", replacing: query)
                    } label: {
                        Label(path, systemImage: "doc").lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                    }
                }
                ForEach(sessions) { session in
                    Button {
                        draft.insert("", replacing: query)
                        draft.references.append(session)
                    } label: {
                        AgentIcon(tool: session.tool, size: 20)
                        VStack(alignment: .leading) {
                            Text(verbatim: session.title.isEmpty ? session.tool.capitalized : session.title)
                            Text(verbatim: session.cwd).font(.caption2).foregroundStyle(.secondary)
                        }.lineLimit(1).truncationMode(.middle).frame(maxWidth: 155, alignment: .leading)
                    }.accessibilityHint("只读引用")
                }
                if members.isEmpty && paths.isEmpty && sessions.isEmpty && targets == nil {
                    Text("请检查 @ 成员名称").foregroundStyle(.secondary)
                }
            }
            .font(.footnote.weight(.medium)).buttonStyle(.plain).frame(minHeight: 44)
        }.disabled(client.busy)
    }

    private var options: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Toggle(isOn: $draft.discuss) {
                    Label("允许接话", systemImage: draft.discuss ? "checkmark" : "bubble.left.and.bubble.right")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(draft.discuss ? SidekickStyle.accent : Color.secondary)
                        .padding(.horizontal, 10).frame(minHeight: 34)
                        .background(draft.discuss ? SidekickStyle.prompt : Color.clear, in: Capsule())
                        .overlay(Capsule().strokeBorder(SidekickStyle.rule))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.toggleStyle(.button).buttonStyle(.plain).disabled(client.busy)
                Group {
                    if targets == nil { Text("请检查 @ 成员名称").foregroundStyle(.red) }
                    else if payload.utf8.count > 8192 { Text("输入内容过长，请减少文字或附件。").foregroundStyle(.red) }
                    else if !draft.files.isEmpty && draft.discuss { Text("允许接话时，其他成员也能读取本轮附件。").foregroundStyle(.secondary) }
                    else if targets?.isEmpty == false { Text("群内可见").foregroundStyle(.secondary) }
                }.font(.caption)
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
            if !room.run.isEmpty {
                Button("停止讨论", systemImage: "stop.fill") {
                    let command: Fields = ["action": "stop", "group_id": room.id, "request_id": room.run]
                    Task { _ = await client.submit(space.link, command) }
                }.labelStyle(.iconOnly).buttonStyle(MessageButtonStyle())
            }
            if room.run.isEmpty || hasDraft {
                ComposerSendButton(ready: ready, action: send)
                    .accessibilityLabel("发送到群聊")
                    .accessibilityIdentifier("groupSend")
            }
        }
    }
}
