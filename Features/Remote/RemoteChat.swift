import Foundation
import Observation

enum ChatPanel: String, Identifiable {
    case transfers = "附件与传输"
    case related = "关联会话"
    case config = "模型与权限", commands = "命令", files = "工作区文件", context = "工作区改动"
    case handover = "交接会话", btw = "旁白追问", request = "等待回复", compact = "压缩上下文"
    var id: String { rawValue }
}

struct FileTransfer: Identifiable {
    let id = UUID()
    let name: String
    let uploading: Bool
    var total = 0
    var completed = 0
    var cancelled = false
    var committing = false
    var reference = ""
    var hash = Data()
}

final class MediaPayload {
    let data: Data
    let hash: Data
    let mime: String

    init(_ data: Data, hash: Data, mime: String) {
        self.data = data
        self.hash = hash
        self.mime = mime
    }
}

/// 一个工作站独享。只有带明确摘要的请求才能跨会话复用已校验的原件。
@MainActor final class VerifiedDownloads {
    private let files = NSCache<NSString, MediaPayload>()

    init() {
        files.totalCostLimit = 48 * 1024 * 1024
        files.countLimit = 36
    }

    func lookup(_ id: String, hash: Data, limit: Int) -> MediaPayload? {
        guard !hash.isEmpty, let file = files.object(forKey: id as NSString),
              file.hash == hash, file.data.count <= limit else { return nil }
        return file
    }

    func store(_ file: MediaPayload, id: String) {
        files.setObject(file, forKey: id as NSString, cost: file.data.count)
    }

    func clear() { files.removeAllObjects() }
}

/// 每条会话或每个群独享读取队列，无摘要的预览仅在当前会话或群内复用。
@MainActor final class MediaCache {
    let downloads: VerifiedDownloads?
    let payloads = NSCache<NSString, MediaPayload>()
    var reading = Set<String>()

    init(downloads: VerifiedDownloads? = nil) {
        self.downloads = downloads
        payloads.totalCostLimit = 24 * 1024 * 1024
        payloads.countLimit = 36
    }
}

@MainActor @Observable
final class RemoteChat {
    let entry: RemoteEntry
    let pty: PTYStream?
    private(set) var link: any ChatChannel
    private(set) var timeline = Timeline()
    private(set) var requests: [Fields] = []
    private(set) var screen = ""
    private(set) var dialog: Fields = [:]
    private(set) var connected = false
    private(set) var closed = false
    private(set) var loading = false
    @ObservationIgnored var stateChanged: ((RemoteChat) -> Void)?
    private(set) var taskFailed = false
    private(set) var working: Bool
    private(set) var tasks: [SessionTask]
    var deliverySupported = false
    @ObservationIgnored var toolSucceeded: ((String) -> Void)?
    @ObservationIgnored private var calls: [String: String] = [:]
    @ObservationIgnored private var completedCalls = Set<String>()
    private struct Pending {
        let id = UUID()
        let text: String
        let after: Int
    }
    private var queued: [Pending] = []
    private var confirmedThrough = 0
    var queuedCount: Int { queued.count }
    var inputBlocked: Bool {
        requests.contains { request in
            guard request.number("kind") == 2 else { return true }
            let detail = request.string("detail")
            if detail.hasPrefix("{"), detail.contains("isBlocking"),
               let meta = try? JSONSerialization.jsonObject(with: Data(detail.utf8)) as? Fields,
               let blocking = meta["isBlocking"] as? Bool { return blocking }
            return !request.string("request_id").hasPrefix("codex-async-")
        }
    }

    var canQueue: Bool {
        canWrite && !busy && running && deliverySupported && entry.backend == 3 && !inputBlocked
    }
    private(set) var busy = false
    private(set) var conversation: String {
        didSet {
            if conversation != oldValue && !conversation.isEmpty { conversationChanged?(conversation) }
        }
    }
    @ObservationIgnored var sessionUpdated: ((RemoteEntry) -> Void)?
    @ObservationIgnored var conversationChanged: ((String) -> Void)?
    private(set) var options = SessionOptions(config: [:])
    var config: Fields { options.config }
    @ObservationIgnored private var configRevision = 0
    @ObservationIgnored private var usageRefresh: Task<Void, Never>?
    @ObservationIgnored var saveText: ((String) throws -> Void)?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    var storageError: String?
    var draft = "" {
        didSet {
            guard saveText != nil, oldValue != draft, !left else { return }
            pendingSave?.cancel()
            pendingSave = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                self?.flushDraft()
            }
            if draft.isEmpty { flushDraft() }
        }
    }

    func flushDraft() {
        guard pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        do { try saveText?(draft); storageError = nil }
        catch { storageError = error.localizedDescription }
    }

    var quote: ChatMessage?
    var error: String?
    var panel: ChatPanel?
    @ObservationIgnored let mediaCache: MediaCache
    var preview: URL?
    var progress: FileTransfer?
    @ObservationIgnored var saveDownload: ((DownloadItem) throws -> Void)?
    var transfers: [FileTransfer] = []

    func cancelTransfer() {
        if progress?.committing == false { progress?.cancelled = true }
    }

    func checkTransfer() throws {
        guard connected, progress?.cancelled == false else { throw CancellationError() }
    }

    func recordTransfer(_ reference: String, hash: Data) {
        guard var item = progress else { return }
        item.reference = reference
        item.hash = hash
        transfers.insert(item, at: 0)
        transfers = Array(transfers.prefix(30))
    }

    var aside: [[String: String]] = []
    private var generation = 0
    @ObservationIgnored private var subscription: UUID?
    private var left = false

    init(entry: RemoteEntry, link: any ChatChannel, nativePTY: Bool = false, downloads: VerifiedDownloads? = nil) {
        mediaCache = MediaCache(downloads: downloads)
        pty = nativePTY && entry.terminal && !entry.sessionID.isEmpty ? PTYStream(id: entry.sessionID) : nil
        self.entry = entry
        self.link = link
        // 尚未分配的临时标识仅用于本机绑定，不能用来读取历史。
        conversation = entry.conversation.hasPrefix("_pending_") ? "" : entry.conversation
        tasks = entry.tasks
        working = entry.activity == 2
        taskFailed = entry.activity == 5
    }

    var base: Fields { ["session_id": entry.sessionID] }
    var canWrite: Bool { connected && !closed && !entry.sessionID.isEmpty }
    var running: Bool { working || timeline.streaming.flag("active") }
    var fields: Fields { ["session_id": entry.sessionID, "tool": entry.tool, "cwd": entry.cwd] }

    func load(_ channel: any ChatChannel) async {
        guard !left, !connected, subscription == nil else { return }
        generation += 1
        let current = UUID()
        subscription = current
        link = channel
        error = nil
        let cursor = entry.terminal || conversation.isEmpty ? 0 : timeline.latestSequence
        timeline.prepareReconnect()
        // A fresh Hello must reconfirm steering support before any running input.
        options = SessionOptions(config: [:])
        channel.listen(entry.sessionID) { [weak self, weak channel] event in
            guard let self, self.subscription == current, self.link === channel else { return }
            self.receive(event)
        }
        do {
            if !entry.sessionID.isEmpty {
                pty?.begin(channel)
                let streams = entry.terminal ? [pty == nil ? 2 : 4] : [1, 3]
                _ = try await channel.call("subscribe", ["session_id": entry.sessionID, "streams": streams,
                                                       "initial_tail_limit": 100, "after_seq": String(cursor)])
            }
            guard current == subscription, !left, link === channel else { return }
            connected = true
            stateChanged?(self)
            if !entry.terminal && !conversation.isEmpty && (cursor == 0 || entry.sessionID.isEmpty) { await history() }
            if canWrite && !entry.terminal && link === channel {
                try? await refreshConfiguration()
                if link === channel { backfillUsage() }
            }
        } catch {
            guard current == subscription, link === channel, !left else { return }
            channel.listen(entry.sessionID, handler: nil)
            subscription = nil
            pty?.stop()
            self.error = error.localizedDescription
        }
    }

    private func applyConfiguration(_ next: Fields) {
        configRevision += 1
        options = SessionOptions(config: next)
        working = next.flag("is_running")
        if working { taskFailed = false }
        stateChanged?(self)
    }

    func refreshConfiguration() async throws {
        guard canWrite else { throw LinkError.offline }
        let channel = link
        let current = generation
        let revision = configRevision
        let result = try await channel.call("get_session_config", base, "session_config")
        try Task.checkCancellation()
        guard current == generation, link === channel, canWrite else { throw CancellationError() }
        guard revision == configRevision else { return }
        guard result.string("session_id") == entry.sessionID else { throw LinkError.invalid }
        applyConfiguration(result)
    }

    /// Never replay a selection. A push can carry newer usage while the mutation is in flight.
    func changeConfiguration(_ field: String, to value: Any) async throws {
        guard canWrite else { throw LinkError.offline }
        let failure: String
        switch field {
        case "model": failure = NSLocalizedString("未确认模型切换", comment: "")
        case "thinking_level": failure = NSLocalizedString("未确认思考强度切换", comment: "")
        case "runtime_mode": failure = NSLocalizedString("未确认权限切换", comment: "")
        default: throw LinkError.invalid
        }
        let originalModel = options.modelID
        func confirms(_ snapshot: Fields) -> Bool {
            guard snapshot.string("session_id") == entry.sessionID else { return false }
            if field == "model", let id = value as? String {
                return !id.isEmpty && SessionOptions(config: snapshot).modelID == id
            }
            if field == "thinking_level", !originalModel.isEmpty,
               SessionOptions(config: snapshot).modelID != originalModel { return false }
            if let text = value as? String { return !text.isEmpty && snapshot.string(field) == text }
            return snapshot.number(field) == (value as? Int)
        }
        usageRefresh?.cancel()
        let channel = link
        let current = generation
        let revision = configRevision
        var request = base
        request[field] = value
        let result = try await channel.call("set_session_config", request, "session_config")
        guard current == generation, link === channel, canWrite else { throw CancellationError() }
        if confirms(result) && configRevision == revision {
            applyConfiguration(result)
        } else if !confirms(config) {
            try await refreshConfiguration()
            guard confirms(config) else { throw LinkError.rejected(failure) }
        }
        backfillUsage()
    }

    private func backfillUsage() {
        usageRefresh?.cancel()
        guard canWrite, !config.isEmpty, !hasUsage else { return }
        let selected = options.modelID
        usageRefresh = Task { [weak self] in
            for delay in [700, 1500, 1500] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, self.canWrite, !self.hasUsage, self.options.modelID == selected else { return }
                try? await self.refreshConfiguration()
            }
        }
    }

    private var hasUsage: Bool { options.contextPercent != nil }

    func history(earlier: Bool = false) async {
        guard !loading, !left, !conversation.isEmpty else { return }
        var body: Fields = ["tool": entry.tool, "conversation_id": conversation, "limit": 100, "before_seq": "0"]
        if earlier {
            guard let anchor = timeline.earliest else { return }
            body["anchor"] = anchor
            body["before_seq"] = anchor.string("seq")
        }
        let current = generation
        loading = true
        defer { if current == generation { loading = false } }
        do {
            let page = try await link.call("get_messages", body, "messages")
            guard current == generation else { return }
            if page.number("reset_reason") != 0 { timeline.reset(); quote = nil; queued.removeAll() }
            for row in page.rows("messages") { confirmQueued(row) }
            timeline.merge(page.rows("messages"), conversation: conversation, more: page.flag("has_more"))
        } catch { if current == generation { self.error = error.localizedDescription } }
    }

    private func recover() {
        generation += 1
        loading = false
        timeline.reset()
        requests = []
        if panel == .request { panel = nil }
        quote = nil
        Task { await history() }
    }

    private func confirmQueued(_ row: Fields) {
        guard let first = queued.first, row.number("role") == 1, row.number("seq") > max(first.after, confirmedThrough),
              row.string("conversation_id").isEmpty || row.string("conversation_id") == conversation else { return }
        let text = row.rows("parts").compactMap { ($0["text"] as? Fields)?.string("text") }.joined(separator: "\n")
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) == first.text.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return }
        confirmedThrough = row.number("seq")
        queued.removeFirst()
    }

    private func observeLiveTools(_ row: Fields) {
        guard connected, row.number("seq") > timeline.latestSequence else { return }
        for part in row.rows("parts") {
            if let call = part["tool_call"] as? Fields, !call.string("call_id").isEmpty, calls.count < 128 {
                calls[call.string("call_id")] = call.string("name")
            }
            guard let result = part["tool_result"] as? Fields else { continue }
            let id = result.string("call_id")
            guard let name = calls.removeValue(forKey: id), !result.flag("is_error"), !name.isEmpty else { continue }
            if completedCalls.count >= 256 { completedCalls.removeAll() }
            if completedCalls.insert(id).inserted { toolSucceeded?(name) }
        }
    }

    private func receive(_ event: Fields) {
        guard !left, !closed, event.string("session_id") == entry.sessionID, !entry.sessionID.isEmpty else { return }
        let previous = timeline.lastEvent
        let seq = event.number("event_seq")
        guard timeline.accept(event: seq) else { return }
        if let pty, let chunk = event["pty_output"] as? Fields {
            pty.receive(chunk)
            return
        }
        defer { stateChanged?(self) }
        if event.flag("reset") || (previous > 0 && seq > previous + 1) { recover() }
        if let message = event["message"] as? Fields {
            let id = message.string("conversation_id")
            guard !id.hasPrefix("_pending_") else { return }
            if conversation.isEmpty { conversation = id }
            guard id.isEmpty || id == conversation else { return }
            confirmQueued(message)
            observeLiveTools(message)
            timeline.merge([message], conversation: conversation)
        } else if let draft = event["draft"] as? Fields {
            timeline.updateDraft(draft)
            working = timeline.streaming.flag("active")
            if working { taskFailed = false }
        } else if let request = event["runtime_request"] as? Fields {
            let id = request.string("request_id")
            requests.removeAll { $0.string("request_id") == id }
            if !request.flag("resolved") && !id.isEmpty { requests.append(request) }
            if panel == .request && (requests.isEmpty || requests.first?.number("kind") == 1) { panel = nil }
        } else if let updated = event["updated"] as? Fields {
            guard updated.string("id") == entry.sessionID, updated.string("tool") == entry.tool else { return }
            tasks = SessionTask.snapshot(updated.rows("tasks"))
            working = updated.number("activity") == 2
            taskFailed = updated.number("activity") == 5
            let next = updated.object("conversation").string("id")
            if !next.isEmpty && !next.hasPrefix("_pending_") && next != conversation {
                queued.removeAll()
                calls.removeAll()
                completedCalls.removeAll()
                confirmedThrough = 0
                conversation = next
                recover()
            }
            sessionUpdated?(RemoteEntry(updated))
        } else if let updated = event["config_updated"] as? Fields {
            if updated.string("session_id") == entry.sessionID {
                let previousModel = options.modelID
                applyConfiguration(updated)
                if previousModel != options.modelID { backfillUsage() }
            }
        } else if let bytes = (event["screen"] as? Fields)?.bytes("ansi") {
            screen = String(decoding: bytes, as: UTF8.self)
                .replacingOccurrences(of: #"\x1b\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        } else if let dialog = event["dialog"] as? Fields {
            self.dialog = dialog
        } else if event["closed"] != nil { finish() }
    }

    func disconnect() {
        usageRefresh?.cancel()
        progress?.cancelled = true
        flushDraft()
        link.listen(entry.sessionID, handler: nil)
        pty?.stop()
        connected = false
        stateChanged?(self)
        subscription = nil
        generation += 1
        loading = false
        requests = []
        queued.removeAll()
        calls.removeAll()
        receipt = nil
        panel = nil
    }

    func leave() {
        flushDraft()
        left = true
        if subscription != nil && !entry.sessionID.isEmpty {
            let channel = link
            let body = base
            Task {
                // A fast reopen may have already replaced this subscription.
                guard channel.listeners[body.string("session_id")] == nil else { return }
                _ = try? await channel.call("unsubscribe", body)
            }
        }
        disconnect()
        mediaCache.payloads.removeAllObjects()
        clearPreview()
    }

    func finish() {
        pty?.stop()
        usageRefresh?.cancel()
        closed = true
        requests = []
        queued.removeAll()
        calls.removeAll()
        receipt = nil
        panel = nil
        working = false
        stateChanged?(self)
    }

    func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, !left else { return }
        busy = true
        error = nil
        let channel = link
        Task {
            defer { busy = false }
            guard !left, connected, channel === link else { return }
            do { try await operation() }
            catch is CancellationError { return }
            catch { self.error = error.localizedDescription }
        }
    }

    func send(queue: Bool = false) {
        guard canWrite, !inputBlocked, (!queue || canQueue), !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let snapshot = draft
        let original = quote
        let text = original?.quoting(in: snapshot) ?? snapshot
        let delivery = queue ? "queue" : (canQueue && config.flag("supports_steer") ? "steer" : "")
        let serial = running && delivery != "steer" && (queue ||
            ["agy", "antigravity", "opencode", "devin", "grok"].contains(entry.tool.lowercased()))
        let current = generation
        perform {
            guard self.generation == current, self.canWrite, !self.inputBlocked else { return }
            var body: Fields = ["session_id": self.entry.sessionID, "text": text, "submit": true]
            if !delivery.isEmpty { body["delivery"] = delivery }
            let pending = Pending(text: text, after: self.timeline.latestSequence)
            if serial {
                guard self.queued.count < 64 else { throw LinkError.limit }
                self.queued.append(pending)
            }
            do { _ = try await self.link.call("input", body) }
            catch {
                self.queued.removeAll { $0.id == pending.id }
                throw error
            }
            guard self.generation == current else { return }
            if self.draft == snapshot { self.draft = "" }
            if self.quote?.id == original?.id { self.quote = nil }
        }
    }

    struct Receipt: Identifiable {
        let id = UUID()
        let label: String
    }
    var receipt: Receipt?

    func reply(to id: String, response: Fields, confirmation: String? = nil) {
        perform {
            guard self.canWrite, self.requests.first?.string("request_id") == id else { throw LinkError.invalid }
            var body = self.base
            body["request_id"] = id
            body.merge(response) { _, new in new }
            let channel = self.link
            let revision = self.generation
            _ = try await channel.call("respond_runtime_request", body)
            guard self.generation == revision, self.link === channel, self.canWrite else { return }
            if let confirmation {
                self.receipt = Receipt(label: confirmation)
            }
            self.requests.removeAll { $0.string("request_id") == id }
            self.stateChanged?(self)
            self.panel = nil
        }
    }

    func key(_ value: Int) {
        perform {
            _ = try await self.link.call("keys", ["session_id": self.entry.sessionID, "keys": [value]])
        }
    }

    func clearPreview() {
        if let preview { try? FileManager.default.removeItem(at: preview.deletingLastPathComponent()) }
        preview = nil
    }
}

/// Unsubscribing detaches the PTY on the workstation. Keep each open tab subscribed
/// until the terminal pane closes, even when a different tab has keyboard focus.
@MainActor @Observable final class TerminalTabs {
    private(set) var opened: [RemoteChat] = []

    func open(_ item: RemoteEntry, link: any ChatChannel) -> RemoteChat {
        for tab in opened { tab.pty?.setSelected(tab.entry.id == item.id) }
        if let existing = opened.first(where: { $0.entry.id == item.id }) { return existing }
        let tab = RemoteChat(entry: item, link: link, nativePTY: true)
        opened.append(tab)
        return tab
    }

    func close(except kept: RemoteChat? = nil) {
        for tab in opened where tab !== kept { tab.leave() }
        opened.removeAll { $0 !== kept }
    }
}
