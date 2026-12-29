import SwiftUI
import BotMotion

struct ConversationView: View {
    let session: DemoSession?
    private var offline: SavedThread?
    let remote: RemoteChat?
    let space: RemoteWorkspace?
    @State private var follow = true
    @State private var inspecting = false
    @Environment(PreviewRouter.self) private var previews
    @State private var requestID: String?
    @State private var lastPrefetch: String?
    @State private var manuallyScrolling = false
    @State private var atBottom = true
    @State private var savedAnchor: String?
    @State private var visibleRows: [String] = []
    @State private var transcript = ConversationTranscript([])
    private var messages: [ChatMessage] { transcript.messages }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage private var quoteID: String
    @State private var searching = false
    @State private var query = ""
    @State private var position = 0
    @State private var hits: [String] = []
    @State private var avatarController = AgentAvatarController()
    @AppStorage(D3Engine.key) private var reactionsEnabled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editingAvatar = false
    @State private var lastStreamLen = 0
    @FocusState private var editing: Bool

    init(session: DemoSession) {
        remote = nil
        space = nil
        self.session = session
        _transcript = State(initialValue: ConversationTranscript(session.messages))
        _quoteID = AppStorage(wrappedValue: "", session.draftKey + ".quote")
    }

    init(remote: RemoteChat, space: RemoteWorkspace) {
        self.remote = remote
        self.space = space
        session = nil
        _quoteID = AppStorage(wrappedValue: "", "demo.unused")
    }

    init(copy: SavedThread, messages: [ChatMessage]) {
        session = nil
        remote = nil
        space = nil
        offline = copy
        _transcript = State(initialValue: ConversationTranscript(messages))
        _quoteID = AppStorage(wrappedValue: "", "demo.unused")
    }

    private var currentHit: String? {
        hits.indices.contains(position) ? hits[position] : nil
    }

    private var navigationTitle: String {
        if let remote, let space { return space.displayTitle(remote.entry) }
        if let offline { return offline.title }
        return NSLocalizedString("本地演示", comment: "")
    }

    private var avatarKey: String {
        guard let remote, let space else { return "" }
        return space.avatarKey(remote.entry)
    }

    private var customAvatar: AgentIdentity? {
        guard let remote, let space, !avatarKey.isEmpty else { return nil }
        return space.avatars.getOrNull(avatarKey, tool: remote.entry.tool)
    }

    private var activeController: AgentAvatarController? {
        guard customAvatar != nil, remote?.canWrite == true, scenePhase == .active else { return nil }
        return avatarController
    }

    private func observeAvatar() {
        guard reactionsEnabled, !reduceMotion, let remote, !remote.entry.terminal,
              !remote.groupManaged, let identity = customAvatar,
              activeController != nil, !editingAvatar, !searching, !inspecting, !previews.isPresenting, remote.panel == nil else {
            avatarController.dialogue.clear()
            return
        }
        avatarController.dialogue.observe(messages: remote.timeline.messages, phase: headerAvatarPhase,
                                          identity: identity, tool: remote.entry.tool)
    }

    private var headerAvatarPhase: String {
        guard let remote else { return "idle" }
        if remote.closed { return "stopped" }
        if !remote.connected { return "dispatch" }
        if let req = remote.requests.first {
            return req.number("kind") == 1 ? "approval" : "question"
        }
        let streaming = remote.timeline.streaming
        if streaming.flag("active") && !streaming.string("thinking").isEmpty && streaming.string("text").isEmpty {
            return "thinking"
        }
        if remote.running { return "working" }
        if remote.taskFailed { return "failed" }
        return "idle"
    }

    var body: some View {
        ScrollViewReader { proxy in
            transcriptList
            .workspaceLinks(remote) { path in
                guard let remote else { return }
                editing = false
                previews.workspace(remote, path: path) {
                    remote.addFile(path)
                    editing = true
                }
            }
            .defaultScrollAnchor(remote != nil && follow && !searching ? .bottom : nil, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { manuallyScrolling = true }
                if phase == .idle && manuallyScrolling {
                    follow = atBottom
                    manuallyScrolling = false
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 12
            } action: { _, reached in
                atBottom = reached
                if manuallyScrolling || reached { follow = reached }
            }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.05) { ids in
                visibleRows = ids
                guard let remote, !follow, !searching, !ids.isEmpty, !remote.loading,
                      remote.timeline.hasMore, let first = messages.first?.id, first != lastPrefetch,
                      messages.prefix(8).contains(where: { ids.contains($0.id) }) else { return }
                lastPrefetch = first
                Task { await remote.history(earlier: true) }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .background(SidekickStyle.paper)
            .toolbar {
                if let remote, !avatarKey.isEmpty {
                    ToolbarItem(placement: .principal) {
                        ConversationTitle(chat: remote, title: navigationTitle, avatar: customAvatar,
                                          phase: headerAvatarPhase, controller: avatarController) {
                            editingAvatar = true
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let savedAnchor {
                        Button("返回阅读位置", systemImage: "arrow.uturn.backward") {
                            self.savedAnchor = nil
                            follow = savedAnchor == "tail"
                            proxy.scrollTo(savedAnchor, anchor: follow ? .bottom : .top)
                        }
                    }
                    Button("搜索消息", systemImage: "magnifyingglass") {
                        editing = false
                        searching.toggle()
                        if !searching { query = "" }
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .accessibilityIdentifier("searchMessages")
                }
            }
            .toolbar {
                if let remote, let space {
                    if let request = remote.requests.first, remote.canWrite {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                requestID = remote.inspectRequest(request.string("request_id"))
                            } label: {
                                Label(request.number("kind") == 1 ? NSLocalizedString("等待审批", comment: "") : NSLocalizedString("等待回答", comment: ""),
                                      systemImage: request.number("kind") == 1 ? "hand.raised.fill" : "questionmark.bubble.fill")
                            }
                            .tint(SidekickStyle.approval)
                            .accessibilityValue(Text(verbatim: String(remote.requests.count)))
                            .accessibilityIdentifier("pendingRequest")
                        }
                    } else if remote.receipt != nil {
                        ToolbarItem(placement: .primaryAction) {
                            Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                                .accessibilityLabel("已提交").accessibilityIdentifier("approvalReceipt")
                        }
                    }
                    if width == .regular && remote.canWrite {
                        ToolbarItem(placement: .primaryAction) {
                            Button("工作区检查器", systemImage: "sidebar.right") { inspecting.toggle() }
                                .accessibilityIdentifier("workspaceInspector")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) { ChatMenu(chat: remote, space: space, avatarController: activeController) }
                }
            }
            .inspector(isPresented: Binding(get: { inspecting || requestID != nil }, set: { visible in
                if !visible {
                    if requestID != nil { requestID = nil }
                    else { inspecting = false }
                }
            })) {
                inspectorContent
            }
            .onReceive(NotificationCenter.default.publisher(for: .dockletRequestOpened)) { note in
                guard let key = note.object as? String, let remote, remote.panel == nil,
                      let id = remote.activateNotification(key) else { return }
                requestID = id
            }
            .onChange(of: requestID) { _, id in remote?.inspectedRequest = id }
            .onChange(of: remote?.sharedPTY != nil) { _, visible in
                if visible { editing = false }
            }
            .onChange(of: remote?.requests.first?.string("request_id")) { _, newID in
                if requestID != newID { requestID = nil }
            }
            .task(id: remote?.receipt?.id) {
                guard let remote, let receipt = remote.receipt else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if remote.receipt?.id == receipt.id { remote.receipt = nil }
            }
            .sheet(isPresented: $editingAvatar) {
                if let remote, let space, !avatarKey.isEmpty {
                    AgentAvatarEditor(store: space.avatars, sessionKey: avatarKey, tool: remote.entry.tool)
                }
            }
            .onChange(of: remote?.canWrite) { _, writable in
                if writable != true {
                    requestID = nil
                    inspecting = false
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if searching {
                    ConversationSearch(query: $query, position: $position, count: hits.count) {
                        searching = false
                        query = ""
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let remote, let space, !searching {
                    RemoteComposer(chat: remote, space: space, editing: $editing, avatarController: activeController,
                                   following: follow, latest: {
                        follow = true
                        proxy.scrollTo("tail", anchor: .bottom)
                    }) { id in
                        editing = false
                        follow = false
                        savedAnchor = visibleRows.first ?? "tail"
                        proxy.scrollTo(id, anchor: .top)
                    }
                } else if let session, !searching {
                    DraftComposer(session: session, editing: $editing,
                                  quote: session.messages.first { $0.id == quoteID },
                                  removeQuote: { quoteID = "" },
                                  jump: { editing = false; proxy.scrollTo(quoteID, anchor: .top) })
                }
            }
            .onChange(of: query) { _, text in
                position = 0
                hits = ChatMessage.results(in: messages, query: text)
            }
            .onAppear { observeAvatar() }
            .onDisappear { avatarController.dialogue.clear() }
            .onChange(of: headerAvatarPhase) { observeAvatar() }
            .onChange(of: customAvatar) { observeAvatar() }
            .onChange(of: [activeController != nil, editingAvatar, searching, inspecting, previews.isPresenting,
                           remote?.groupManaged == true, remote?.panel != nil, remote?.busy == true,
                           reactionsEnabled, reduceMotion]) { observeAvatar() }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                observeAvatar()
            }
            .onChange(of: remote?.timeline.revision, initial: true) { previous, _ in
                guard let remote else { return }
                observeAvatar()
                let updated = ConversationTranscript(remote.timeline.messages)
                transcript = updated
                if searching {
                    let match = currentHit
                    hits = ChatMessage.results(in: updated.messages, query: query)
                    position = match.flatMap { hits.firstIndex(of: $0) } ?? 0
                } else if (follow && !manuallyScrolling) || previous == 0 {
                    proxy.scrollTo("tail", anchor: .bottom)
                }
            }
            .onChange(of: remote?.conversation) { old, new in
                if let old, !old.isEmpty, old != new {
                    lastStreamLen = 0
                    editingAvatar = false
                    avatarController.dialogue.clear()
                    observeAvatar()
                }
            }
            .onChange(of: remote?.timeline.streaming.string("turn_id")) { _, _ in lastStreamLen = 0 }
            .onChange(of: remote?.timeline.streaming.number("revision")) { _, _ in
                if follow && !searching && !manuallyScrolling { proxy.scrollTo("tail", anchor: .bottom) }
                let len = (remote?.timeline.streaming.string("text").count ?? 0) + (remote?.timeline.streaming.string("thinking").count ?? 0)
                if len > lastStreamLen {
                    activeController?.onStreamChunk(chars: len - lastStreamLen)
                }
                lastStreamLen = len
            }
            .onChange(of: currentHit) { _, id in
                if let id { follow = false; proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    @ViewBuilder private var inspectorContent: some View {
        if let remote, let space {
            ZStack {
                if inspecting {
                    ChatTools(panel: .context, chat: remote, space: space, closePanel: { inspecting = false })
                        .opacity(requestID == nil ? 1 : 0)
                        .disabled(requestID != nil)
                        .accessibilityHidden(requestID != nil)
                }
                if let requestID, requestID == remote.requests.first?.string("request_id") {
                    ChatTools(panel: .request, chat: remote, space: space, closePanel: { self.requestID = nil },
                              showRequest: { self.requestID = remote.inspectRequest($0) })
                        .id(requestID)
                }
            }.inspectorColumnWidth(min: 300, ideal: 360, max: 460)
        }
    }

    private var transcriptList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if let remote {
                    TranscriptHeader(chat: remote)
                } else if let offline {
                    Text(String(format: NSLocalizedString("离线副本 · %1$@", comment: ""), "\(offline.savedAt.formatted())")).font(.footnote).foregroundStyle(.secondary)
                } else if let session {
                    Text(session.title)
                    .font(.title.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                }
                ForEach(messages) { message in
                    messageView(message)
                        .id(message.id)
                }
                if let remote {
                    StreamingReply(chat: remote, avatar: customAvatar, phase: headerAvatarPhase,
                                   controller: activeController)
                    Color.clear.frame(height: 1).id("tail")

                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, width == .regular ? 32 : 20)
            .padding(.vertical, width == .regular ? 32 : 16)
            .frame(maxWidth: SidekickStyle.readingWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private func messageView(_ message: ChatMessage) -> some View {
        let term = message.id == currentHit ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let user = message.role == .user
        let blocks = remote?.timeline.displayBlocks(for: message) ?? message.blocks
        let canAct = transcript.tasks[message.id]?.pending != true
        let quotable = canAct && (remote?.canWrite ?? (session != nil))
        return VStack(alignment: .leading, spacing: 8) {
            if !user {
                HStack(spacing: 8) {
                    if message.role == .assistant {
                        if let tool = remote?.entry.tool ?? offline?.tool {
                            let live = transcript.latestAnswer == message.id && remote?.running != true
                            AgentIconOrAvatar(tool: tool, identity: customAvatar, iconSize: 24, avatarSize: 26,
                                              phase: live ? headerAvatarPhase : "still",
                                              controller: live ? activeController : nil, mirror: live)
                        } else { DockletMark(size: 24) }
                    }
                    Text(author(message.role)).font(.subheadline.weight(.semibold))
                    Spacer()
                    if quotable { MessageActions(message: message) { reply(message) } }
                }
            }
            HStack(alignment: .center, spacing: 4) {
                if user {
                    Spacer(minLength: 12)
                    if quotable { MessageActions(message: message) { reply(message) } }
                }
                if let prompt = transcript.tasks[message.id], term.isEmpty {
                    VStack(alignment: .trailing, spacing: 8) {
                        GroupTaskCard(prompt: prompt)
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                            if case .media = block { content(block, term: "", role: message.role) }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                            content(block, term: term, role: message.role)
                        }
                    }
                    .padding(.horizontal, user ? 16 : 0)
                    .padding(.vertical, user ? 12 : 0)
                    .background(user ? SidekickStyle.prompt : Color.clear,
                                in: .rect(topLeadingRadius: 20, bottomLeadingRadius: 20,
                                          bottomTrailingRadius: 6, topTrailingRadius: 20))
                }
                if !user { Spacer(minLength: 0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            if quotable { Button("引用", systemImage: "arrowshape.turn.up.left") { reply(message) } }
            if canAct {
                Button("复制全文", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.markdown }
                ShareLink(item: message.markdown) { Label("分享消息", systemImage: "square.and.arrow.up") }
            }
        }
    }

    private func author(_ role: ChatMessage.Role) -> String {
        switch role {
        case .user: NSLocalizedString("我", comment: "")
        case .assistant: customAvatar?.name ?? remote?.entry.tool ?? offline?.tool ?? "Docklet"
        case .system: NSLocalizedString("系统", comment: "")
        case .tool: NSLocalizedString("工具", comment: "")
        }
    }

    private func reply(_ message: ChatMessage) {
        searching = false
        query = ""
        if let remote { remote.quote = message } else { quoteID = message.id }
        editing = true
    }

    @ViewBuilder private func content(_ block: ChatMessage.Block, term: String, role: ChatMessage.Role) -> some View {
        switch block {
        case .text(let text):
            MessageProse(source: text, term: term)
        case let .code(filename, source):
            ReplyCode(language: filename, source: source, role: role, query: term)
        case let .detail(title, content):
            DisclosureGroup {
                Text(AttributedString(content).marking(term)).font(.footnote.monospaced())
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(title, systemImage: title == NSLocalizedString("思考", comment: "") ? "brain" : "terminal")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Capsule().fill(SidekickStyle.accent.opacity(0.26)).frame(width: 2)
            }
        case let .media(id, name, hash):
            ChatAttachment(chat: remote, id: id, name: name, hash: hash).id(id).id(hash)
                .id(id)
        }
    }
}

extension AttributedString {
    func marking(_ term: String) -> AttributedString {
        guard !term.isEmpty else { return self }
        var output = self
        let text = String(characters)
        var start = text.startIndex
        while start < text.endIndex,
              let match = text.range(of: term, options: .caseInsensitive, range: start..<text.endIndex, locale: .current),
              match.upperBound > start {
            if let range = Range(match, in: output) {
                output[range].backgroundColor = .yellow
                output[range].foregroundColor = .black
            }
            start = match.upperBound
        }
        return output
    }
}
