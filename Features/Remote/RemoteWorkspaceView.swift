import SwiftUI

struct RemoteWorkspaceView: View {
    @Bindable var space: RemoteWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var width
    @FocusState private var searching: Bool
    @State private var query = ""
    @State private var selectedGroup: HistoryGroup?
    @State private var creating = false
    @State private var showingAgentGroups = false
    @State private var column: NavigationSplitViewColumn = .sidebar
    @AppStorage(SessionIDs.Key.remotePinned.rawValue) private var stars = SessionIDs()
    @AppStorage(SessionIDs.Key.remoteArchived.rawValue) private var archive = SessionIDs()

    private struct Rows {
        var pinned: [HistoryGroup] = []
        var others: [HistoryGroup] = []
        var projects: [String: [HistoryGroup]] = [:]
        var sources: [HistoryKey: RemoteEntry] = [:]
        var activities: [HistoryKey: Int] = [:]
    }

    private var rows: Rows {
        var result = Rows()
        let history = space.scope != 0
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var pinned = Set<String>()
        var matches: [RemoteEntry] = []
        for item in (history ? space.history : space.live) {
            let key = space.storageKey(item)
            if history {
                guard archive.contains(key) == (space.scope == 2) else { continue }
                result.sources[item.historyKey] = item
            }
            if !term.isEmpty {
                let nickname = space.avatars.getOrNull(space.avatarKey(item), tool: item.tool)?.name ?? ""
                let project = space.projects.owner(item.projectKey)?.name ?? ""
                let fields = [space.displayTitle(item), item.title, item.preview, item.cwd, item.tool, item.conversation, nickname, project]
                guard fields.contains(where: { $0.localizedCaseInsensitiveContains(term) }) else { continue }
            }
            if stars.contains(key) { pinned.insert(item.id) }
            matches.append(item)
        }
        let groups: [HistoryGroup]
        if history {
            for live in space.live where !live.conversation.isEmpty { result.activities[live.historyKey] = live.activity }
            let keys = Set(matches.filter { pinned.contains($0.id) }.map(\.historyKey))
            groups = HistoryGroup.group(matches, pinned: keys, searching: !term.isEmpty)
        } else {
            let order = Dictionary(space.projects.order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
            groups = matches.sorted { (order[$0.projectKey] ?? Int.max) < (order[$1.projectKey] ?? Int.max) }
                .map { HistoryGroup(main: $0) }
        }
        for group in groups {
            if pinned.contains(group.id) { result.pinned.append(group) }
            else if term.isEmpty, let folder = space.projects.owner(group.main.projectKey) {
                result.projects[folder.id, default: []].append(group)
            } else { result.others.append(group) }
        }
        return result
    }

    private var scopePicker: some View {
        HStack(spacing: 10) {
            Picker("会话", selection: $space.scope) {
                Text("进行中").tag(0)
                Text("历史").tag(1)
                Text("归档").tag(2)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("sessionScope")
            if space.busy { ProgressView().controlSize(.small) }
            else {
                Image(systemName: space.link == nil ? "wifi.slash" : "lock.fill")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityLabel(space.link == nil ? Text("工作站已断开") : Text("已加密连接"))
            }
        }
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    private var sessionList: some View {
        List {
            scopePicker
            if let error = space.error {
                Text(error).font(.callout).foregroundStyle(.secondary)
                if space.link == nil {
                    Button("重新连接") { Task { await space.reconnect() } }.disabled(space.busy)
                }
            }
            let results = rows
            if !results.pinned.isEmpty {
                Section("置顶") { ForEach(results.pinned) { row($0, in: results) } }
            }
            ForEach(space.projects.folders) { folder in
                if let members = results.projects[folder.id] {
                    Section {
                        if !folder.collapsed { ordered(members, results: results) }
                    } header: {
                        ProjectHeader(space: space, folder: folder, entries: members.map(\.main))
                    }
                }
            }
            ordered(results.others, results: results)
            if results.pinned.isEmpty && results.others.isEmpty && results.projects.isEmpty && space.error == nil {
                if query.isEmpty {
                    ContentUnavailableView {
                        Label("暂无会话", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        EmptyView()
                    } actions: {
                        if space.scope == 0 {
                            Button("新建会话") { creating = true }
                                .buttonStyle(.bordered).disabled(space.link == nil)
                        }
                    }
                    .listRowBackground(Color.clear)
                } else { ContentUnavailableView.search(text: query) }
            }
            if space.scope != 0 && !space.page.isEmpty {
                Button("加载更早的历史") { Task { await space.refresh(more: true) } }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(space.station.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: NSLocalizedString("搜索已加载的会话", comment: ""))
        .searchFocused($searching)
        .refreshable { await space.refresh() }
        .task(id: space.scope) { await space.refresh() }
        .task(id: phase == .active && !showingAgentGroups && !creating && space.scope == 0 && space.link != nil) {
            guard phase == .active, !showingAgentGroups, !creating, space.scope == 0, let link = space.link else { return }
            while !Task.isCancelled {
                let active = space.live.contains { $0.activity == 2 || $0.tasks.contains(where: \.active) }
                do { try await Task.sleep(for: .seconds(active ? 5 : 20)) } catch { return }
                guard space.link === link, space.scope == 0 else { return }
                await space.refresh(quietly: true)
            }
        }
    }

    private var sidebar: some View {
        sessionList
            .toolbar {
                ToolbarItem(placement: .secondaryAction) {
                    Button("搜索已加载的会话", systemImage: "magnifyingglass") { searching = true }
                        .keyboardShortcut("k", modifiers: .command)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("断开工作站", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Agent 群聊", systemImage: "person.3") { showingAgentGroups = true }
                        .disabled(space.link == nil)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("新建会话", systemImage: "square.and.pencil") { creating = true }
                        .disabled(space.link == nil)
                        .accessibilityIdentifier("addSession")
                }
            }
            .sheet(item: $selectedGroup) { group in relatedSheet(group) }
            .sheet(isPresented: $showingAgentGroups, onDismiss: {
                if width == .compact && column == .sidebar { space.select(nil) }
            }) {
                WorkspaceGroups(space: space)
            }
            .sheet(isPresented: $creating) { NewSession(space: space) }
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 410)
    }

    @ViewBuilder private var selectedSession: some View {
        if let chat = space.chat {
            HStack(spacing: 0) {
                if chat.pty == nil {
                    ConversationView(remote: chat, space: space)
                        .id(ObjectIdentifier(chat))
                        .task { await chat.load(chat.link) }
                        .frame(maxWidth: chat.sharedPTY != nil && width == .compact ? 0 : .infinity)
                        .clipped()
                        .allowsHitTesting(chat.sharedPTY == nil || width != .compact)
                        .opacity(chat.sharedPTY != nil && width == .compact ? 0 : 1)
                        .accessibilityHidden(chat.sharedPTY != nil && width == .compact)
                    if let shared = chat.sharedPTY {
                        TerminalPane(chat: chat, space: space, pipe: shared, side: true, collapsed: false)
                    }
                }
                let collapsed = width == .compact && space.sideTerminal != nil
                if space.sideTerminal != nil && !collapsed { Divider() }
                let terminal = space.sideTerminal ?? chat
                if let pipe = terminal.pty {
                    TerminalPane(chat: terminal, space: space, pipe: pipe, side: terminal !== chat, collapsed: collapsed)
                        .frame(width: collapsed ? 0 : nil)
                        .opacity(collapsed ? 0 : 1)
                        .allowsHitTesting(!collapsed)
                        .accessibilityHidden(collapsed)
                }
            }
        } else {
            ContentUnavailableView("选择会话", systemImage: "text.bubble")
        }
    }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            sidebar
        } detail: {
            selectedSession
        }
        .navigationSplitViewStyle(.balanced)
        .task(id: phase == .active ? space.disconnectRevision : -1) {
            guard phase == .active, space.link == nil else { return }
            for delay in [1, 3, 8] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard space.link == nil else { return }
                await space.reconnect()
            }
        }
        .task(id: phase == .active && space.link != nil && !showingAgentGroups) {
            guard phase == .active, !showingAgentGroups, space.link != nil else { return }
            await space.syncGroupLinks()
        }
        .onChange(of: space.chat?.entry.id) { _, id in
            if id != nil && !showingAgentGroups { column = .detail }
        }
        .onChange(of: column) { _, current in
            if current == .sidebar { space.select(nil) }
        }
        .onChange(of: phase) { _, value in
            if value != .active { space.chat?.flushDraft() }
            else if let chat = space.chat { chat.stateChanged?(chat) }
        }
        .overlay { if phase != .active { SidekickStyle.paper.ignoresSafeArea() } }
    }

    @ViewBuilder private func ordered(_ groups: [HistoryGroup], results: Rows) -> some View {
        if space.scope == 0 && query.isEmpty {
            ForEach(groups) { row($0, in: results) }
                .onMove { source, destination in
                    var keys = groups.map { $0.main.projectKey }
                    keys.move(fromOffsets: source, toOffset: destination)
                    space.projects.reorder(keys)
                }
        } else {
            ForEach(groups) { row($0, in: results) }
        }
    }

    private func relatedSheet(_ group: HistoryGroup) -> some View {
        let results = rows
        return NavigationStack {
            List {
                ForEach([2, 1], id: \.self) { kind in
                    let children = group.related.filter { $0.relation == kind }
                    if !children.isEmpty {
                        Section(kind == 2 ? NSLocalizedString("分支", comment: "") : NSLocalizedString("子任务 · 只读", comment: "")) {
                            ForEach(children) { entry in
                                row(HistoryGroup(main: entry), in: results, parent: group.main.historyKey)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(SidekickStyle.sidebar)
            .navigationTitle(space.displayTitle(group.main)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { selectedGroup = nil } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func open(_ item: RemoteEntry) {
        selectedGroup = nil
        space.select(item)
        column = .detail
    }

    private func row(_ group: HistoryGroup, in results: Rows, parent: HistoryKey? = nil) -> some View {
        let item = group.main
        let source = item.sourceKey.flatMap { key -> String? in
            guard key != parent else { return nil }
            return results.sources[key].map { space.displayTitle($0) } ?? String(key.conversation.prefix(12))
        }
        let activity = item.sessionID.isEmpty ? results.activities[item.historyKey] ?? item.activity : item.activity
        return WorkspaceEntry(space: space, item: item, source: source, activity: activity,
                              relatedCount: group.related.count, stars: $stars, archive: $archive,
                              open: { open(item) }, openRelated: { selectedGroup = group },
                              moved: { selectedGroup = nil })
    }
}

private struct WorkspaceEntry: View {
    let space: RemoteWorkspace
    let item: RemoteEntry
    let source: String?
    let activity: Int
    let relatedCount: Int
    @Binding var stars: SessionIDs
    @Binding var archive: SessionIDs
    let open: () -> Void
    let openRelated: () -> Void
    let moved: () -> Void
    @State private var editingAvatar = false
    @State private var stopping = false
    @State private var creatingProject = false
    @State private var name = ""

    var body: some View {
        let key = space.storageKey(item)
        let pinned = stars.contains(key)
        let archived = archive.contains(key)
        let id = space.conversationID(item)
        let resolvedActivity = space.activity(item, fallback: activity)
        let avatarPhase = switch space.link == nil ? -1 : resolvedActivity {
        case -1: "dispatch"
        case 2: "working"
        case 3: "approval"
        case 4: "question"
        case 5: "failed"
        default: "idle"
        }
        return SessionEntryRow(entry: item, title: space.displayTitle(item), source: source,
                               activity: resolvedActivity,
                               selected: space.chat?.entry.id == item.id, relatedCount: relatedCount,
                               avatar: space.avatars.getOrNull(space.avatarKey(item), tool: item.tool),
                               avatarPhase: avatarPhase,
                               openRelated: openRelated,
                               open: open)
        .disabled(space.link == nil)
        .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(SidekickStyle.rule)
        .sheet(isPresented: $editingAvatar, onDismiss: {
            if item.conversation.isEmpty {
                space.avatars.trackStart(tool: item.tool, sid: item.sessionID, instance: item.instance)
            }
        }) {
            AgentAvatarEditor(store: space.avatars, sessionKey: space.avatarKey(item), tool: item.tool)
        }
        .swipeActions(edge: .leading) {
            Button(pinned ? NSLocalizedString("取消置顶", comment: "") : NSLocalizedString("置顶", comment: ""), systemImage: "pin") {
                stars.toggle(key)
            }.tint(SidekickStyle.accent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if item.isDesktop { Button("解除接管", systemImage: "eject", role: .destructive) { stopping = true } }
            else if item.sessionID.isEmpty {
                Button(archived ? NSLocalizedString("恢复", comment: "") : NSLocalizedString("归档", comment: ""), systemImage: "archivebox") { archive.toggle(key); moved() }
            }
        }
        .confirmationDialog(item.isDesktop ? NSLocalizedString("解除桌面接管？电脑上的原终端将继续运行。", comment: "") : NSLocalizedString("结束工作站上的会话？", comment: ""),
                            isPresented: $stopping, titleVisibility: .visible) {
            Button(item.isDesktop ? NSLocalizedString("解除接管", comment: "") : NSLocalizedString("结束会话", comment: ""), role: .destructive) { Task { await space.stop(item) } }
        }
        .alert("新建工程", isPresented: $creatingProject) {
            TextField("工程名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("创建") { space.projects.create(name, member: item.projectKey) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .contextMenu {
            Button(pinned ? NSLocalizedString("取消置顶", comment: "") : NSLocalizedString("置顶", comment: ""), systemImage: "pin") { stars.toggle(key); moved() }
            Menu("移入工程", systemImage: "folder") {
                Button("新建工程", systemImage: "folder.badge.plus") { name = ""; creatingProject = true }
                let current = space.projects.owner(item.projectKey)
                ForEach(space.projects.folders) { folder in
                    Button(folder.name, systemImage: current?.id == folder.id ? "checkmark" : "folder") {
                        space.projects.move(item.projectKey, to: folder.id)
                    }
                }
                if current != nil {
                    Button("移出工程", systemImage: "folder.badge.minus") { space.projects.move(item.projectKey, to: nil) }
                }
            }
            Button("编辑头像", systemImage: "person.crop.circle") { editingAvatar = true }
            if item.sessionID.isEmpty {
                Button(archived ? NSLocalizedString("恢复", comment: "") : NSLocalizedString("归档", comment: ""), systemImage: "archivebox") { archive.toggle(key); moved() }
            }
            if !id.isEmpty {
                Button("复制对话 ID", systemImage: "doc.on.doc") { UIPasteboard.general.string = id }
            }
            if !item.sessionID.isEmpty {
                Divider()
                Button(item.isDesktop ? NSLocalizedString("解除接管", comment: "") : NSLocalizedString("结束会话", comment: ""),
                       systemImage: item.isDesktop ? "eject" : "stop.circle", role: .destructive) { stopping = true }
            }
        }
    }
}

private struct ProjectHeader: View {
    let space: RemoteWorkspace
    let folder: SessionProjects.Folder
    let entries: [RemoteEntry]
    @State private var name = ""
    @State private var renaming = false
    @State private var removing = false

    var body: some View {
        let active = entries.filter { $0.activity == 2 || $0.tasks.contains(where: \.active) }.count
        HStack {
            Button {
                withAnimation(.snappy) { space.projects.toggle(folder.id) }
            } label: {
                HStack {
                    Image(systemName: folder.collapsed ? "folder.fill" : "folder")
                    Text(verbatim: folder.name).lineLimit(1)
                    Text(verbatim: String(entries.count)).monospacedDigit().foregroundStyle(.secondary)
                    if active > 0 {
                        Label(String(active), systemImage: "waveform").foregroundStyle(SidekickStyle.accent)
                    }
                    Spacer()
                    Image(systemName: folder.collapsed ? "chevron.right" : "chevron.down").font(.caption)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu("管理工程", systemImage: "ellipsis") {
                Button("重命名", systemImage: "pencil") { name = folder.name; renaming = true }
                Button("删除工程", systemImage: "trash", role: .destructive) { removing = true }
            }.frame(minWidth: 44, minHeight: 44)
        }
        .font(.subheadline.weight(.medium)).textCase(nil)
        .alert("重命名", isPresented: $renaming) {
            TextField("工程名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { space.projects.rename(folder.id, to: name) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("删除工程并保留所有会话？", isPresented: $removing, titleVisibility: .visible) {
            Button("删除工程", role: .destructive) { space.projects.remove(folder.id) }
        }
    }
}
