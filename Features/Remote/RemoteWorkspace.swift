import Foundation
import Observation
import CryptoKit
import BotMotion

@Observable @MainActor
final class RemoteWorkspace: Identifiable {
    let account: AccountModel
    let station: Station
    let avatars: AgentIdentities
    private let downloads = VerifiedDownloads()
    private let projectKey: String
    var projects: SessionProjects {
        didSet {
            if projects != oldValue, let data = try? JSONEncoder().encode(projects) {
                UserDefaults.standard.set(data, forKey: projectKey)
            }
        }
    }
    private(set) var link: (any ChatChannel)?
    private var stopChannel: (() -> Void)?
    var tools: [String] = []
    private var quotas: [String: Fields] = [:]

    func quota(for chat: RemoteChat) -> Fields {
        chat.options.quota(cached: quotas[chat.entry.tool.lowercased()] ?? [:])
    }

    private func rememberQuota(_ value: Fields, tool: String) {
        let key = tool.lowercased()
        guard !key.isEmpty, !value.isEmpty else { return }
        if let previous = quotas[key], previous.number("updated_unix_ms") > value.number("updated_unix_ms") { return }
        quotas[key] = value
    }
    var folders: [String] = []
    var capabilities: [String] = []
    var live: [RemoteEntry] = []
    var history: [RemoteEntry] = []
    var page = ""
    var error: String?
    var busy = false
    private(set) var disconnectRevision = 0
    private var refreshing = false
    var chat: RemoteChat?
    let terminalTabs = TerminalTabs()
    private(set) var sideTerminal: RemoteChat?
    var supportsPTY: Bool { capabilities.contains("native_pty_v1") }
    var terminals: [RemoteEntry] { live.filter(\.terminal) }

    func showTerminal(_ item: RemoteEntry?) {
        if let item {
            guard let link, supportsPTY, item.terminal, chat?.entry.terminal == false,
                  sideTerminal?.entry.id != item.id else { return }
            sideTerminal = terminalTabs.open(item, link: link)
        } else if sideTerminal != nil {
            terminalTabs.close()
            sideTerminal = nil
        }
    }
    var scope = 0
    private var drafts: [String: String] = [:]
    private var closing = false
    private var generation = 0

    init(account: AccountModel, station: Station) {
        self.account = account
        self.station = station
        avatars = AgentIdentities(stationId: station.id)
        let identity = [account.address, account.session?.tokens.device_id ?? "", station.id].joined(separator: "\u{0}")
        let key = "projects." + Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
        projectKey = key
        projects = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SessionProjects.self, from: $0) } ?? SessionProjects()
    }

    #if DEBUG
    func useFixture(_ fixture: any ChatChannel) {
        link = fixture
        capabilities = ["desktop_preview_v5"]
        if ProcessInfo.processInfo.arguments.contains("-test-groups") { capabilities.append("agent_group_v1") }
        if ProcessInfo.processInfo.arguments.contains("-test-desktop-sessions") {
            capabilities += ["desktop_sessions_v1", "native_pty_v1", "pi_terminal_return_v1"]
        }
        if ProcessInfo.processInfo.arguments.contains("-test-queue") { capabilities.append("input_delivery_v1") }
        if ProcessInfo.processInfo.arguments.contains("-test-terminal") {
            capabilities.append("native_pty_v1")
            folders = ["/workspace/Docklet"]
        }
    }
    #endif

    func open(device: DeviceSession, pin: Data, secret: Data?) async throws {
        let channel = try BridgeLink(device: device, id: station.id, pin: pin, psk: secret)
        do {
            let hello = try await channel.start()
            guard !closing, !Task.isCancelled else { throw CancellationError() }
            if secret != nil { try account.remember(station, key: pin, for: device) }
            tools = hello.rows("tools").filter { $0.flag("installed") }.map { $0.string("name") }
            quotas.removeAll()
            for item in hello.rows("tools") { rememberQuota(item.object("quota"), tool: item.string("name")) }
            folders = hello.rows("workspaces").map { $0.string("cwd") }
            capabilities = hello["capabilities"] as? [String] ?? []
            link = channel
            stopChannel = { [weak channel] in channel?.stop() }
            channel.disconnected = { [weak self, weak channel] in
                guard let self, self.link === channel else { return }
                self.link = nil
                self.generation += 1
                self.disconnectRevision += 1
                self.terminalTabs.close(except: self.sideTerminal ?? self.chat)
                self.chat?.disconnect()
                self.sideTerminal?.disconnect()
                self.error = LinkError.offline.localizedDescription
            }
        } catch {
            channel.stop()
            throw error
        }
    }

    func reconnect() async {
        guard !closing, !busy, link == nil else { return }
        busy = true
        defer { busy = false }
        do {
            let device = try await account.credentials()
            guard let pin = device.pins?[station.id] else { throw LinkError.handshake }
            try await open(device: device, pin: pin, secret: nil)
            error = nil
            if let chat, let link {
                chat.deliverySupported = capabilities.contains("input_delivery_v1")
                await chat.load(link)
                if self.link === link { await sideTerminal?.load(link) }
            }
            else { await refresh() }
        } catch { self.error = error.localizedDescription }
    }

    func close() {
        closing = true
        generation += 1
        terminalTabs.close()
        sideTerminal = nil
        if chat?.pty == nil { chat?.leave() }
        link = nil
        stopChannel?()
        chat = nil
        drafts.removeAll()
        downloads.clear()
    }

    func refresh(more: Bool = false, quietly: Bool = false) async {
        guard let link, !quietly || !refreshing else { return }
        refreshing = true
        generation += 1
        let current = generation
        defer { if current == generation || link !== self.link { refreshing = false } }
        let historyMode = scope != 0
        if !quietly { error = nil }
        do {
            if historyMode {
                let result = try await link.call("list_history", ["limit": 50, "page_token": more ? page : ""], "history")
                guard current == generation, self.link === link, !Task.isCancelled else { return }
                let entries = result.rows("entries").map { RemoteEntry($0, history: true) }
                var seen = Set<String>()
                history = ((more ? history : []) + entries).filter { !$0.conversation.isEmpty && seen.insert($0.id).inserted }
                page = result.string("next_page_token")
            } else {
                let result = try await link.call("list_sessions", [:], "sessions")
                guard current == generation, self.link === link, !Task.isCancelled else { return }
                for (tool, quota) in result.object("tool_quotas") {
                    if let value = quota as? Fields { rememberQuota(value, tool: tool) }
                }
                live = result.rows("sessions").map { RemoteEntry($0) }.filter { !$0.sessionID.isEmpty }
                var updated = projects
                for entry in live {
                    updated.bind(entry)
                    avatars.promote(tool: entry.tool, conversation: entry.conversation, sid: entry.sessionID, instance: entry.instance)
                }
                if projects != updated { projects = updated }
            }
            error = nil
        } catch { if !quietly && current == generation && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func select(_ item: RemoteEntry?) {
        let native = supportsPTY && item?.terminal == true && link != nil
        sideTerminal = nil
        if !native { terminalTabs.close() }
        if let old = chat {
            drafts[old.entry.id] = old.draft
            if old.pty == nil { old.leave() }
        }
        chat = nil
        guard let item, let link else { return }
        if native {
            chat = terminalTabs.open(item, link: link)
            return
        }
        let next = RemoteChat(entry: item, link: link, downloads: downloads)
        next.deliverySupported = capabilities.contains("input_delivery_v1")
        if let library = account.library {
            next.saveDownload = { [station] item in try library.saveDownload(item, station: station.id) }
        }
        if !item.sessionID.isEmpty && !item.terminal {
            let alerts = account.session == nil ? nil : SessionAlerts(
                tool: item.tool, stationId: station.id, convId: item.conversation, sid: item.sessionID)
            // 同轮只记最后一次有效操作。断开、任务失败和切换对话都不结算。
            var habit: (conversation: String, action: String)?
            next.toolSucceeded = { [weak next] action in
                guard let next, AvatarHabit(tool: action) != nil else { return }
                habit = (next.conversation, action)
            }
            next.stateChanged = { [weak self] chat in
                alerts?.refresh(chat)
                guard let self, self.chat === chat, chat.canWrite, !chat.taskFailed,
                      let event = habit, event.conversation == chat.conversation else { habit = nil; return }
                guard !chat.running, !chat.inputBlocked else { return }
                self.avatars.learn(self.avatarKey(item), tool: item.tool, action: event.action)
                habit = nil
            }
        }
        if !item.sessionID.isEmpty {
            next.sessionUpdated = { [weak self, weak next] row in
                guard let self, let next, self.chat === next,
                      let index = self.live.firstIndex(where: { $0.id == row.id }) else { return }
                self.live[index] = row
            }
            next.conversationChanged = { [weak self, weak next] id in
                guard let self, let next, self.chat === next,
                      let index = self.live.firstIndex(where: { $0.id == item.id }) else { return }
                let initial = self.live[index].conversation
                self.avatars.promote(tool: item.tool, conversation: id, sid: item.sessionID, instance: item.instance,
                                     observed: initial.isEmpty || initial.hasPrefix("_pending_"))
                self.live[index].conversation = id
                self.projects.bind(self.live[index])
            }
        }
        if !item.sessionID.isEmpty, !item.terminal, let library = account.library {
            let key = draftKey(item)
            do { next.draft = try library.draft(key) }
            catch { next.draft = drafts[item.id] ?? ""; next.storageError = error.localizedDescription }
            next.saveText = { text in try library.saveDraft(text, id: key) }
        } else { next.draft = drafts[item.id] ?? "" }
        chat = next
    }

    func start(tool: String, cwd: String, resume: String = "", fork: Bool = false,
               terminal: Bool = false, beside: RemoteChat? = nil, avatar: AgentIdentity? = nil) async throws {
        guard let link else { throw LinkError.offline }
        let original = chat
        let originalSide = sideTerminal
        var fields: Fields = ["tool": tool, "cwd": cwd]
        if fork { fields["fork"] = ["conversation_id": resume] }
        else if terminal { fields["pty"] = ["cols": 80, "rows": 24] }
        else {
            fields["native"] = Fields()
            fields["resume_conversation_id"] = resume
        }
        let reply = try await link.call("start_session", fields, "session_started")
        guard self.link === link else { throw LinkError.offline }
        let started = RemoteEntry(reply.object("session"))
        if let avatar, !started.sessionID.isEmpty, !started.terminal, started.tool == avatar.tool, resume.isEmpty, !fork {
            let key = AgentIdentities.key(tool: started.tool, conversation: started.conversation, sid: started.sessionID)
            avatars.save(key, avatar)
            avatars.trackStart(tool: started.tool, sid: started.sessionID, instance: started.instance)
        }
        // A late start reply must not take focus from a different tab.
        if chat !== original || sideTerminal !== originalSide {
            let row = started
            guard !row.sessionID.isEmpty else { throw LinkError.invalid }
            live = [row] + live.filter { $0.id != row.id }
            return
        }
        if let beside {
            let row = RemoteEntry(reply.object("session"))
            guard row.terminal, !row.sessionID.isEmpty else { throw LinkError.invalid }
            live = [row] + live.filter { $0.id != row.id }
            if chat === beside { showTerminal(row) }
        } else { try activate(reply.object("session")) }
    }

    func resume(_ item: RemoteEntry) async throws {
        guard let link, item.relation != 1, !item.conversation.isEmpty else { throw LinkError.invalid }
        let result = try await link.call("list_sessions", [:], "sessions")
        guard self.link === link, chat?.entry == item else { return }
        let matches = result.rows("sessions").filter { row in
            row.string("tool") == item.tool && row.string("cwd") == item.cwd &&
            row.object("conversation").string("id") == item.conversation
        }
        if let exact = matches.first(where: { $0.string("id") == item.liveID }) {
            try activate(exact)
        } else if matches.count == 1, let row = matches.first {
            try activate(row)
        } else if !matches.isEmpty {
            throw LinkError.rejected(NSLocalizedString("有多个运行中的实例，请在「进行中」选择。", comment: ""))
        } else if item.resumable {
            try await start(tool: item.tool, cwd: item.cwd, resume: item.conversation)
        } else { throw LinkError.rejected(NSLocalizedString("工作站上的会话已经结束。", comment: "")) }
    }

    func switchMode(_ source: RemoteChat) async throws {
        guard let link, chat === source, !source.entry.isDesktop, source.canWrite, !source.running, source.requests.isEmpty else { throw LinkError.invalid }
        let row: Fields
        if source.entry.terminal {
            let native = ["source_terminal_id": source.entry.sessionID]
            let reply = try await link.call("start_session", ["tool": "pi", "cwd": source.entry.cwd,
                                            "native": native], "session_started")
            row = reply.object("session")
        } else {
            let reply = try await link.call("switch_to_terminal", ["session_id": source.entry.sessionID,
                                            "cols": 80, "rows": 24], "switch_to_terminal_resp")
            row = reply.object("session")
        }
        guard self.link === link, chat === source else { return }
        try activate(row)
        live.removeAll { $0.id == source.entry.id && $0.id != chat?.entry.id }
        if !source.draft.isEmpty { chat?.draft = source.draft }
    }

    func activate(_ session: Fields) throws {
        try activate(RemoteEntry(session))
    }

    func activate(_ row: RemoteEntry) throws {
        guard !row.sessionID.isEmpty else { throw LinkError.invalid }
        generation += 1
        refreshing = false
        scope = 0
        live = [row] + live.filter { $0.id != row.id }
        select(row)
    }

    private func draftKey(_ item: RemoteEntry) -> String {
        let key = [station.id, item.tool, item.cwd, item.sessionID, item.conversation]
        return Data(SHA256.hash(data: Data(key.joined(separator: "\u{0}").utf8))).base64EncodedString()
    }

    func displayTitle(_ item: RemoteEntry) -> String {
        guard !item.sessionID.isEmpty, chat?.entry.id == item.id else { return item.label }
        return live.first { $0.id == item.id && $0.conversation == conversationID(item) }?.label ?? item.label
    }

    func activity(_ item: RemoteEntry, fallback: Int) -> Int {
        guard let chat, !chat.entry.sessionID.isEmpty else { return fallback }
        let sameHistory = item.sessionID.isEmpty && item.tool == chat.entry.tool && item.conversation == chat.conversation
        guard chat.entry.id == item.id || sameHistory else { return fallback }
        if chat.closed { return 0 }
        guard chat.connected else { return fallback }
        if let request = chat.requests.first { return request.number("kind") == 1 ? 3 : 4 }
        return chat.running ? 2 : 1
    }

    func conversationID(_ item: RemoteEntry) -> String {
        if !item.sessionID.isEmpty, let chat, chat.entry.id == item.id, !chat.conversation.isEmpty {
            return chat.conversation
        }
        return item.conversation
    }

    func avatarKey(_ item: RemoteEntry) -> String {
        AgentIdentities.key(tool: item.tool, conversation: conversationID(item), sid: item.sessionID)
    }

    func storageKey(_ item: RemoteEntry, forCopy: Bool = false) -> String {
        let id = forCopy ? item.copyID(conversation: conversationID(item)) : item.id
        let identity = [account.address, account.session?.tokens.device_id ?? "", station.id, id]
        return Data(SHA256.hash(data: Data(identity.joined(separator: "\u{0}").utf8))).base64EncodedString()
    }
}

extension RemoteWorkspace {
    func quota(tool: String) -> Fields { quotas[tool.lowercased()] ?? [:] }

    func refreshQuotas() async throws {
        guard let link else { throw LinkError.offline }
        let snapshot = try await link.call("list_sessions", [:], "sessions")
        guard self.link === link else { throw LinkError.offline }
        for (tool, value) in snapshot.object("tool_quotas") {
            if let quota = value as? Fields { rememberQuota(quota, tool: tool) }
        }
    }

    func stop(_ entry: RemoteEntry) async {
        guard let link, !entry.sessionID.isEmpty else { return }
        let current = live.first { $0.id == entry.id } ?? (chat?.entry.id == entry.id ? chat?.entry : nil)
        guard let current, current.instance == entry.instance, current.tool == entry.tool else { return }
        do {
            _ = try await link.call("stop_session", ["session_id": entry.sessionID])
            guard self.link === link else { return }
            if chat?.entry.id == entry.id { chat?.finish() }
            if sideTerminal?.entry.id == entry.id { showTerminal(nil) }
            if let tab = terminalTabs.opened.first(where: { $0.entry.id == entry.id }) { tab.finish() }
            live.removeAll { $0.id == entry.id }
        } catch {
            guard self.link === link else { return }
            self.error = error.localizedDescription
            if chat?.entry.id == entry.id { chat?.error = error.localizedDescription }
        }
    }

    func linkGroup(id: String, name: String, members: [(tool: String, conversation: String, sid: String)]) {
        projects.linkGroup(id: id, name: name, members: members)
    }

    /// 群首轮可能在用户返回列表后才分配实例。此处只读快照，不重发讨论。
    func syncGroupLinks() async {
        guard let link, capabilities.contains("agent_group_v1") else { return }
        let members = AgentIdentities(stationId: station.id, groupMembers: true)
        for delay in [0, 2, 4, 8, 16, 30, 30] {
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                guard self.link === link, !Task.isCancelled else { return }
                let response = try await link.call("agent_group", ["action": "list"], "agent_group_resp")
                guard self.link === link, !Task.isCancelled else { return }
                var pending = false, changed = false
                for fields in response.rows("groups") {
                    let room = AgentRoom(fields: fields)
                    let profiles = room.profiles
                    let linked = profiles.values.filter(\.bound)
                    linkGroup(id: room.id, name: room.name, members: linked.map { ($0.tool, $0.conversation, $0.sessionID) })
                    for p in linked {
                        avatars.bindGroup(members, memberKey: room.avatarKey(p.tool), tool: p.tool,
                                          conversation: p.conversation, sid: p.sessionID, automatic: p.automatic)
                        if !live.contains(where: { $0.tool == p.tool && $0.sessionID == p.sessionID && $0.conversation == p.conversation }),
                           response.rows("sessions").compactMap(GroupSession.init).contains(where: p.matches) { changed = true }
                    }
                    if !room.run.isEmpty && linked.count < room.members.count { pending = true }
                }
                if changed && scope == 0 { await refresh() }
                if !pending || !response.flag("auto_sessions_supported") { return }
            } catch { return }
        }
    }
}
