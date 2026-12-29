import Foundation

@MainActor private final class GroupLink: ChatChannel {
    var listeners: [String: (Fields) -> Void] = [:]
    var requests: [Fields] = []
    var extra: Fields = [:]
    var failure: Int?
    var snapshot: Fields = [
        "id": "test-group-111", "members": ["codex", "claude", "pi"],
        "name": "Synthetic", "revision": "2", "stage": "idle"
    ]

    func call(_ kind: String, _ body: Fields, _ response: String) async throws -> Fields {
        precondition(kind == "agent_group" && response == "agent_group_resp")
        requests.append(body)
        if let failure { throw GroupRequestError(code: failure) }
        switch body.string("action") {
        case "list":
            return ["available": snapshot["members"] as Any, "groups": [snapshot]]
        case "get":
            if body.number("revision") == snapshot.number("revision") { return extra }
            return extra.merging(["group": snapshot]) { _, value in value }
        case "send":
            if let ids = body["attachment_ids"] as? [String] {
                precondition(ids == ["agf-abc"] && body.string("text").isEmpty)
                snapshot["posts"] = [["seq": "2", "kind": "question", "request_id": body.string("request_id"), "attachments": [
                    ["media_id": "agf-abc", "filename": "test.png"]
                ]] as Fields]
                return ["group": snapshot]
            }
            throw LinkError.timeout
        case "delete":
            return [:]
        default: throw LinkError.invalid
        }
    }
}

@main enum GroupContract {
    @MainActor static func main() async throws {
        try await invitationsAndUpdates()
        try taskPrompts()
        try decisionWindows()
        let link = GroupLink()
        let client = GroupClient()
        await client.refresh(link)
        guard let room = client.rooms.first else { throw LinkError.invalid }
        precondition(room.targets("a@codex.com") == [])
        precondition(room.targets("＠Pi，讨论下\n@CODEX") == ["codex", "pi"])
        precondition(room.targets("@小王") == nil)
        precondition(room.targets("@Pi、@Codex") == ["codex", "pi"])
        precondition(room.targets("@other") == nil)
        var active = link.snapshot
        active["stage"] = "answer"
        active["run_id"] = "demo"
        active["posts"] = [
            ["request_id": "demo", "kind": "question", "mentions": ["codex", "pi"]] as Fields,
            ["request_id": "demo", "kind": "answer", "author": "pi"] as Fields
        ]
        precondition(AgentRoom(fields: active).typing.isEmpty)
        active["speakers"] = ["codex"]
        precondition(AgentRoom(fields: active).typing == ["codex"])
        active["stage"] = "review"
        active["speakers"] = ["pi"]
        precondition(AgentRoom(fields: active).typing == ["pi"])
        precondition(room.avatarKey("pi") != room.avatarKey("codex"))
        client.select(room)
        await client.refresh(link)
        precondition(link.requests.last?.string("revision") == "0")
        await client.refresh(link)
        precondition(link.requests.last?.string("revision") == "2" && client.room?.name == "Synthetic")
        let sent = await client.submit(link, ["action": "send"])
        precondition(!sent && client.failed)
        link.snapshot["revision"] = "3"
        link.snapshot["posts"] = [["seq": "1", "kind": "question", "text": "public"]]
        await client.refresh(link)
        precondition(link.requests.map { $0.string("action") } == ["list", "get", "get", "send", "get"])
        precondition(client.room?.posts.first?.text == "public")
        let before = link.requests.count
        let command: Fields = ["action": "send", "group_id": room.id, "request_id": "test-request"]
        let failed = await client.submit(link, command) { _ in throw LinkError.offline }
        precondition(!failed && link.requests.count == before && !client.busy)
        let uploaded = await client.submit(link, command) { active in
            precondition(active === link && client.busy)
            return ["agf-abc"]
        }
        precondition(uploaded && client.room?.posts.first?.attachments.first?.name == "test.png")
        let retry = await client.submit(link, command) { _ in throw LinkError.invalid }
        precondition(retry && client.room?.posts.first?.attachments.first?.id == "agf-abc")
        let deleted = await client.submit(link, ["action": "delete"])
        precondition(deleted && client.room == nil && !client.busy)
    }

    @MainActor private static func invitationsAndUpdates() async throws {
        let link = GroupLink()
        let row: Fields = ["tool": "pi", "conversation_id": "conversation", "session_id": "native",
                           "model": "small", "state": "approval", "cwd": "/workspace/Docklet",
                           "title": "Preview", "models": ["small", "large"]]
        guard let target = GroupSession(row) else { throw LinkError.invalid }
        precondition(target.matches("docklet") && target.matches("Pi") && target.matches("prev"))
        precondition(!target.matches("missing") && target.models == ["small", "large"])
        var pending = row
        pending["conversation_id"] = "_pending_22"
        precondition(GroupSession(pending) == nil)
        let initial = AgentRoom(fields: link.snapshot)
        var draft = GroupSettings(initial)
        var pi = GroupProfile("pi")
        pi.name = "小派"
        pi.model = "vendor/code-1.0"
        pi.role = "设计"
        draft.profiles["pi"] = pi
        precondition(draft.valid)
        pi.name = "Codex"
        precondition(!pi.valid)
        pi.name = "Bad name"
        precondition(!pi.valid)
        pi.name = "小派"
        pi.model = "model --extra"
        precondition(!pi.valid)
        draft.invite(target)
        let profile = draft.profile("pi")
        precondition(profile.name == "小派" && profile.role == "设计" && profile.model.isEmpty)
        precondition(profile.matches(target) && !profile.automatic)
        let current = draft.command(room: initial, request: "request")
        precondition(current.rows("profiles").last?.string("session_id") == target.id)
        precondition(current.rows("profiles").last?.string("conversation_id") == target.conversation)
        draft.profiles["pi"]?.bind(nil)
        precondition(!draft.profile("pi").bound && draft.profile("pi").name == "小派")
        draft.profiles["codex"] = GroupProfile("codex", fields: ["name": "小派"])
        precondition(!draft.valid)

        let client = GroupClient()
        client.select(initial)
        let names = ["pi": "小派", "codex": "Codex", "claude": "小派2"]
        let text = "邮箱 a@domain.dev 请@小派看看 @Pi@Codex"
        precondition(initial.targets(text, names: names) == ["codex", "pi"])
        precondition(initial.targets("＠小派2检查", names: names) == ["claude"])
        precondition(initial.targets("@PiX", names: names) == nil)
        precondition(initial.targets("@新人", names: names) == nil)
        precondition(initial.targets("先看@Pi.swift 和 @src/tests.swift @./LICENSE", names: names) == [])
        precondition(initial.targets("先看 \u{60}@Pi\u{60} 再问 @Codex", names: names) == ["codex"])
        let quote = GroupQuote(id: 5, author: "测试", text: "找 @Pi\n@Codex")
        precondition(initial.targets(quote.quoting("请＠小派2确认"), names: names) == ["claude"])
        precondition(initial.targets("@重复", names: ["pi": "重复", "claude": "重复"]) == nil)
        let typed = "前文 @小 后文"
        let cursor = typed.index(typed.startIndex, offsetBy: 5)
        guard let query = GroupMentions(names).query(in: typed, cursor: cursor) else { throw LinkError.invalid }
        precondition(typed[query] == "@小")
        precondition(GroupMentions(names).query(in: text, cursor: text.endIndex) == nil)
        let fileText = "看看＠src"
        let fileQuery = GroupMentions(names).query(in: fileText, cursor: fileText.endIndex)
        precondition(fileQuery.map { fileText[$0] } == "＠src")

        link.snapshot["run_id"] = "run-100"
        link.snapshot["stage"] = "updating"
        link.snapshot["speakers"] = ["pi", "invalid"]
        link.snapshot["profiles"] = [profile.fields]
        var external = row
        external["tool"] = "codex"
        external["conversation_id"] = "other"
        external["session_id"] = "external"
        guard let reference = GroupSession(external) else { throw LinkError.invalid }
        link.extra = ["sessions": [external, row]]
        let active = AgentRoom(fields: link.snapshot)
        precondition(active.typing == ["pi"])
        guard let changed = active.rolesCommand(["pi": " 执行者 ", "codex": ""]) else { throw LinkError.invalid }
        precondition(changed.string("action") == "roles" && changed.string("continue_run_id") == "run-100")
        precondition(changed.string("group_id") == active.id && changed.number("revision") == active.revision)
        precondition(changed["profiles"] == nil && changed["members"] == nil && changed["text"] == nil)
        precondition(changed.rows("role_changes").count == 1)
        precondition(changed.rows("role_changes").first?.string("previous_role") == "设计")
        precondition(changed.rows("role_changes").first?.string("role") == "执行者")
        precondition(active.rolesCommand(["pi": ""])?.rows("role_changes").first?.string("role") == "")
        precondition(active.rolesCommand(["pi": "设计"]) == nil)
        precondition(active.rolesCommand(["removed": "测试"]) == nil)
        precondition(active.rolesCommand(["pi": String(repeating: "测", count: 171)]) == nil)
        await client.refresh(link)
        precondition(active.externalSessions(client.sessions) == [reference])
        precondition(active.fileSource(client.sessions) == target)
        let referencing = client.sendCommand(active, request: "q2", text: "test", targets: [], discuss: true,
                                             names: names, references: [reference])
        precondition(referencing?["reference_session_ids"] as? [String] == ["external"])
        precondition(referencing?.string("text") == "test" && referencing?["mentions"] as? [String] == [])
        precondition(client.sendCommand(active, request: "q2", text: text, targets: [], discuss: true,
                                        names: names, references: [target]) == nil)
        precondition(client.sendCommand(active, request: "q2", text: text, targets: [], discuss: true,
                                        names: names, references: [reference, reference]) == nil)
        guard let command = client.sendCommand(active, request: "q2", text: text, targets: ["pi"], discuss: true, names: names)
        else { throw LinkError.invalid }
        precondition(command.string("continue_run_id") == "run-100" && command.string("request_id") == "q2")
        precondition(command.flag("allow_listeners") && !command.flag("brief"))
        precondition(command.rows("display_names").count == 2 && command.rows("display_names").last?.string("name") == "小派")
        let direct = client.sendCommand(active, request: "q3", text: text, targets: ["pi"], discuss: false, names: names)
        precondition(direct?.flag("brief") == true && direct?.flag("allow_listeners") == false)
        let resolved = try await client.resolve(link, tool: "pi")
        precondition(resolved == target && link.requests.last?["revision"] == nil)
        var reused = row
        reused["conversation_id"] = "changed"
        link.extra["sessions"] = [reused]
        let moved = try await client.resolve(link, tool: "pi")
        precondition(moved == nil)
        precondition(client.sendCommand(active, request: "q2", text: text, targets: [], discuss: true,
                                        names: names, references: [reference]) == nil)
        link.failure = 3
        let stale = await client.submit(link, command) { _ in ["agf-abc"] }
        precondition(!stale && !client.invalidateReceipts)
        link.failure = 1
        let invalid = await client.submit(link, command) { _ in ["agf-abc"] }
        precondition(!invalid && client.invalidateReceipts)
        link.failure = 2
        var removed: String?
        await client.refresh(link) { removed = $0.id }
        precondition(removed == initial.id && client.room == nil && !client.offline)
    }

    private static func taskPrompts() throws {
        let intro = "你在自己的工作会话中参与群聊。member_profiles human_question public_history group_self NO_REPLY\n"
        let payload = #"{"members":["pi","codex"],"self":"pi","stage":"answer","member_profiles":[{"member":"pi","name":"小派","role":"UI"}],"human_question":{"author":"human","seq":4,"topic":4,"kind":"question","text":"小派负责界面","attachments":[{"name":"test.md"}]},"public_history":[]}"#
        let input = intro + payload + "\n" + #"{"attachment_inputs":[{"excerpt":"internal"}]}"#
        guard let task = GroupTaskPrompt(text: input) else { throw LinkError.invalid }
        precondition(task.summary == "小派负责界面\ntest.md" && task.member == "小派" && task.role == "UI")
        precondition(task.publicReply("NO_REPLY").isEmpty)
        precondition(task.publicReply(#"{"group_self":{"name":"小派"}}"# + "\n完成") == "完成")
        precondition(task.publicReply(#"{"group_self":{"name":"小派","role":"界面"}}"#) == "小派 · 界面")
        precondition(GroupTaskPrompt(text: payload) == nil && GroupTaskPrompt(text: input + "\nextra") == nil)
        let update = "接续本轮群聊。NO_REPLY\n" + #"{"self":"pi","stage":"review","turn":"turn-0000001","topic":4,"names":{"codex":"甲"},"public_history":[{"seq":5,"topic":4,"author":"codex","kind":"answer","text":"已审核"}]}"#
        guard let prompt = GroupTaskPrompt(text: update) else { throw LinkError.invalid }
        precondition(prompt.review && prompt.replies.first?.author == "甲" && prompt.question.isEmpty)
        precondition(GroupTaskPrompt(text: update.replacingOccurrences(of: "codex", with: "pi")) == nil)
        precondition(GroupTaskPrompt(text: update.replacingOccurrences(of: #""seq":5"#, with: #""seq":4"#)) == nil)
        let roles = "接续本轮群聊。用户调整了群内分工。NO_REPLY\n"
        let roleFields = #""group_roles":{"pi":"执行者","codex":""}"#
        let notice = roles + #"{"self":"pi","# + roleFields + "}"
        let notification = GroupTaskPrompt(text: notice)
        precondition(notification?.roles.count == 2 && notification?.summary.contains("执行者") == true)
        precondition(notification?.publicReply("NO_REPLY") == "")
        precondition(GroupTaskPrompt(text: notice.replacingOccurrences(of: "执行者", with: String(repeating: "a", count: 513))) == nil)
        precondition(GroupTaskPrompt(text: notice.replacingOccurrences(of: "用户调整了群内分工。", with: "")) == nil)
        let merged = roles + #"{"self":"pi","stage":"review","turn":"turn-0000001","topic":4,"public_history":[],"# + roleFields + "}"
        precondition(GroupTaskPrompt(text: merged)?.roles.first?.text == "执行者")
        let pending = "接续本轮群聊。NO_REPLY\n" + #"{"self":"pi","stage":"review","turn":"turn-0000001","topic":4,"public_history":[],"awaiting_delivery":true}"#
        precondition(GroupTaskPrompt(text: pending)?.pending == true)
    }

    private static func decisionWindows() throws {
        let members = ["codex", "pi", "claude"]
        let configured: Set<String> = ["codex", "pi"]
        func snapshot(_ posts: [Fields], stage: String = "answer", roster: [String]? = nil) -> AgentRoom {
            AgentRoom(fields: ["id": "synthetic", "members": roster ?? members, "posts": posts, "stage": stage])
        }
        func question(_ seq: Int, _ key: String, _ text: String, mentions: [String] = ["pi"]) -> Fields {
            ["kind": "question", "author": "human", "seq": seq, "topic_seq": seq,
             "request_id": key, "text": text, "mentions": mentions]
        }
        func answer(_ seq: Int, _ text: String, author: String = "pi", topic: Int = 5,
                    request: String = "first", kind: String = "answer") -> Fields {
            ["kind": kind, "author": author, "seq": seq, "topic_seq": topic, "request_id": request, "text": text]
        }
        let initial = snapshot([])
        let first = question(5, "first", "一起看看")
        let posts = [first, answer(6, "第一版"), answer(7, "不投递", kind: "error"), answer(8, "NO_REPLY_END"),
                     answer(9, "过期", topic: 3), answer(10, "未确认", request: "foreign"),
                     answer(11, "未知成员", author: "other"),
                     answer(12, "{\"group_self\":{}}\n公开部分", kind: "review")]
        let complete = snapshot(posts)
        var window = GroupDecisionWindow()
        precondition(window.observe(complete, configured: configured).isEmpty)
        precondition(window.accept(previous: initial, current: complete, request: "first", open: true, configured: configured))
        let visible = window.observe(complete, configured: configured)
        precondition(visible["claude"] == nil)
        precondition(visible["codex"]?.map(\.role) == ["user", "peer", "peer"])
        precondition(visible["pi"]?.map(\.role) == ["user", "assistant", "assistant"])
        precondition(visible["pi"]?.map(\.text) == ["一起看看", "第一版", "公开部分"])
        precondition(visible["codex"]?.first?.audience == ["pi"])
        precondition(visible["codex"]?.last?.agent == "pi" && visible["codex"]?.last?.audience == [])
        precondition(window.observe(complete, configured: configured).isEmpty)
        let amended = posts + [question(13, "second", "限额七十", mentions: ["codex"])]
        let revised = snapshot(amended, stage: "updating")
        precondition(window.accept(previous: complete, current: revised, request: "second", open: false, configured: configured))
        let direct = window.observe(revised, configured: configured)
        precondition(direct["pi"] == nil && direct["codex"]?.last?.text == "限额七十")
        precondition(!window.accept(previous: revised, current: revised, request: "first", open: true, configured: configured))
        let late = amended + [answer(14, "迟到答复")]
        precondition(window.observe(snapshot(late), configured: configured).isEmpty)
        let many = late + (15...25).map { answer($0, "第\($0)条", author: "codex", topic: 13, request: "second") }
        let result = window.observe(snapshot(many), configured: configured)
        precondition(result["codex"]?.map(\.text) == (18...25).map { "第\($0)条" })
        let oversized = many + [answer(26, String(repeating: "🐾", count: 2049), topic: 13, request: "second")]
        precondition(window.observe(snapshot(oversized), configured: configured).isEmpty && window.discarded)
        let fresh = oversized + [answer(27, "新答复", topic: 13, request: "second")]
        let resumed = window.observe(snapshot(fresh), configured: configured)
        precondition(resumed["codex"]?.map(\.text) == ["新答复"] && !window.discarded)
        precondition(window.observe(snapshot(many, stage: "interrupted"), configured: configured).isEmpty)
        precondition(window.listeners.isEmpty)
        precondition(window.accept(previous: initial, current: complete, request: "first", open: false, configured: configured))
        let next = snapshot(posts, roster: ["pi", "claude"])
        precondition(window.observe(next, configured: configured).isEmpty && window.listeners.isEmpty)
        let all = snapshot([question(26, "third", "进展", mentions: [])])
        precondition(window.accept(previous: complete, current: all, request: "third", open: false, configured: configured))
        precondition(window.observe(all, configured: configured).count == 2)
        let another = snapshot([question(27, "other", "另一设备")])
        precondition(window.observe(another, configured: configured).isEmpty && window.listeners.isEmpty)
        for (state, phase) in [("idle", "working"), ("working", "working"), ("input", "question"), ("approval", "approval")] {
            guard let session = GroupSession(["session_id": "session", "conversation_id": "conv", "tool": "pi", "state": state])
            else { throw LinkError.invalid }
            precondition(session.speakingPhase == phase && session.awaitingUser == (phase != "working"))
        }
    }
}
