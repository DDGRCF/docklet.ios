import Foundation

@MainActor private final class DesktopChannel: ChatChannel {
    var listeners: [String: (Fields) -> Void] = [:]
    var actions = [String]()
    var reply: Fields = [:]

    func call(_ kind: String, _ body: Fields, _ response: String) async throws -> Fields {
        precondition(kind == "desktop_sessions" && response == "desktop_sessions_resp")
        actions.append(body.string("action"))
        if actions.count == 1 { precondition(body.count == 1) }
        else { precondition(body.count == 2 && body.string("token") == "ticket") }
        return reply
    }
}

@MainActor func workstationContract() async throws {
    for (value, status) in [(1, HandoverReceipt.Context.notRequested), (2, .empty), (3, .included)] {
        let receipt = try HandoverReceipt(["context_status": value, "handed_over_prompt": "same prompt"])
        precondition(receipt.context == status && receipt.prompt == "same prompt")
    }
    for response: Fields in [["handed_over_prompt": "missing context"], ["context_status": 1],
                             ["context_status": 4, "handed_over_prompt": "unknown context"]] {
        do {
            _ = try HandoverReceipt(response)
            preconditionFailure("不接受缺字段或状态未知的交接回执")
        } catch LinkError.invalid {}
    }
    let required = ["chat_identity_v2", "input_delivery_v1", "native_access_v1", "agent_group_v2", "agent_reference_v1"]
    try WorkstationProtocol.validate(["capabilities": required + ["native_pty_v1"]])
    for missing in required {
        do {
            try WorkstationProtocol.validate(["capabilities": required.filter { $0 != missing }])
            preconditionFailure("缺少工作站必需能力")
        } catch LinkError.handshake {}
    }
    let event: Fields = ["session_id": "s", "event_seq": "1"]
    guard case .event = try WorkstationProtocol.incoming(["version": 3, "event": event]),
          case .response(2) = try WorkstationProtocol.incoming(["version": 3, "id": "7", "reply_to": "2", "ack": Fields()])
    else { preconditionFailure("有效帧未按 V3 分派") }
    for malformed: Fields in [
        ["version": 2, "event": event], ["version": 3, "id": "1", "event": event],
        ["version": 3, "event": ["session_id": "s"]], ["version": 3, "reply_to": "1", "ack": Fields()],
        ["version": 3, "id": "7", "ack": Fields()]
    ] {
        do {
            _ = try WorkstationProtocol.incoming(malformed)
            preconditionFailure("收到无效的事件或响应编号")
        } catch LinkError.invalid {}
    }
    try await historyContract()
    await draftContract()
    let link = DesktopChannel()
    let desktop = DesktopCandidates(link: link)
    let row: Fields = ["tool": "pi", "cwd": "/work", "title": "A sample", "conversation": ["id": "c"]]
    func offer(_ mode: String, token: String = "ticket") -> Fields {
        ["token": token, "entry": row, "mode": mode]
    }
    precondition(DesktopOffer(offer("unknown")) == nil && DesktopOffer(offer("")) == nil)
    link.reply = ["candidates": [offer("wait"), offer("view"), offer("view", token: "other")]]
    precondition(link.actions.isEmpty)
    let offers = try await desktop.scan()
    precondition(offers.count == 2 && offers[0].matches("SAMPLE") && offers[0].matches(" /work ") && !offers[0].matches("codex"))
    precondition(offers[1].mode == .view)
    do {
        _ = try await desktop.request(offers[0], claim: true)
        fatalError("Wait must not start a session")
    } catch LinkError.invalid {}
    link.reply = ["candidates": [offer("resume", token: "foreign")]]
    do {
        _ = try await desktop.request(offers[0], claim: false)
        fatalError("Foreign ticket accepted")
    } catch LinkError.invalid {}
    link.reply = ["candidates": [offer("resume")]]
    guard case let .changed(next) = try await desktop.request(offers[0], claim: false) else { fatalError() }
    precondition(next.mode == .resume && link.actions == ["scan", "status", "status"])
    link.reply = ["session": ["id": "s", "tool": "pi", "backend": 3, "live": true, "cwd": "/work",
                                "conversation": ["id": "wrong"]] as Fields]
    do {
        _ = try await desktop.request(next, claim: true)
        fatalError("Wrong desktop conversation accepted")
    } catch LinkError.invalid {}
    link.reply = ["session": ["id": "s", "tool": "pi", "backend": 3, "live": true, "cwd": "/work",
                                "conversation": ["id": "c"]] as Fields]
    guard case let .opened(entry) = try await desktop.request(next, claim: true) else { fatalError() }
    precondition(!entry.isDesktop && !entry.terminal && link.actions.last == "claim")
    link.reply = ["session": ["id": "desktop:t", "tool": "pi", "backend": 1, "live": true, "cwd": "/work",
                                "conversation": ["id": "c"]] as Fields]
    guard let attach = DesktopOffer(offer("attach")),
          case let .opened(term) = try await desktop.request(attach, claim: true) else { fatalError() }
    precondition(term.isDesktop && term.terminal)

    var page = DesktopTranscript()
    func message(_ id: Int, _ role: Int) -> Fields {
        ["conversation_id": "c", "seq": String(id), "id": "m\(id)", "role": role, "parts": [["text": ["text": "demo"]]]]
    }
    try page.apply(["messages": [message(3, 4), message(4, 2)], "has_more": true], conversation: "c")
    let request = try page.request(for: next.entry)
    precondition(request.string("before_seq") == "3" && request.object("anchor").string("message_id") == "m3")
    try page.apply(["messages": [message(1, 1), message(2, 3), message(4, 2)]], conversation: "c")
    precondition(page.lines.map(\.id) == [1, 4] && !page.more)
    try page.apply(["messages": [message(2, 2)], "reset_reason": 2], conversation: "c")
    precondition(page.lines.map(\.id) == [2])
    var unbound = message(3, 2)
    unbound.removeValue(forKey: "conversation_id")
    do {
        try page.apply(["messages": [unbound], "reset_reason": 2], conversation: "c")
        fatalError("Missing conversation accepted")
    } catch LinkError.invalid {}
    precondition(page.lines.map(\.id) == [2])

    let pending = RemoteEntry(["id": "s", "tool": "pi"])
    let bound = RemoteEntry(["id": "s", "tool": "pi", "conversation": ["id": "c"]])
    let other = RemoteEntry(["id": "x", "tool": "codex", "conversation": ["id": "c"]])
    var projects = SessionProjects()
    projects.create("demo", member: pending.projectKey)
    projects.reorder([pending.projectKey, other.projectKey])
    let manual = projects.folders[0].id
    let members = [(tool: "pi", conversation: "c", sid: "s"), ("codex", "c", "x")]
    projects.linkGroup(id: "a", name: "demo", members: members)
    projects.bind(bound)
    precondition(projects.order == [bound.projectKey, other.projectKey])
    precondition(projects.owner(bound.projectKey)?.id == manual && projects.owner(other.projectKey)?.id == "group:a")
    projects.remove("group:a")
    let stored = try JSONEncoder().encode(projects)
    projects = try JSONDecoder().decode(SessionProjects.self, from: stored)
    projects.linkGroup(id: "a", name: "demo", members: members)
    precondition(projects.owner(other.projectKey) == nil && projects.folders.count == 1)
    print("Desktop discovery, transcript and project contracts passed")
}

@MainActor private final class HistoryChannel: ChatChannel {
    var listeners: [String: (Fields) -> Void] = [:]
    var modes: [String] = []
    var attachError: Error?
    var restoreError: Error?
    var session: Fields = ["id": "s", "tool": "pi", "live": true,
                           "conversation": ["id": "a", "provider": "pi", "resumable": true] as Fields]
    var onAttach: (() async throws -> Void)?

    func call(_ kind: String, _ body: Fields, _ response: String) async throws -> Fields {
        guard kind == "start_session" else { return [:] }
        precondition(response == "session_started" && body.string("tool") == "pi" && body.string("cwd") == "/work")
        precondition(body.string("resume_conversation_id") == "a" && body.count == 4)
        if body["attach_existing"] != nil {
            modes.append("attach")
            try await onAttach?()
            if let attachError { throw attachError }
        } else {
            precondition(body["native"] != nil)
            modes.append("native")
            if let restoreError { throw restoreError }
        }
        return ["session": session]
    }
}

@MainActor private func historyContract() async throws {
    let row: Fields = ["tool": "pi", "cwd": "/work", "updated_unix_ms": "5",
                       "conversation": ["id": "a", "resumable": true] as Fields]
    let item = RemoteEntry(row, history: true)
    var pages = HistoryPages()
    var newer = row
    newer["updated_unix_ms"] = "6"
    var other = row
    other["tool"] = "codex"
    try pages.apply(["entries": [row, row], "next_page_token": "first"], token: "")
    try pages.apply(["entries": [newer, other, row], "next_page_token": "second"], token: "first")
    precondition(pages.entries == [RemoteEntry(newer, history: true), RemoteEntry(other, history: true)])
    do {
        try pages.apply(["entries": [row], "next_page_token": "first"], token: "second")
        fatalError("Repeated cursor")
    } catch LinkError.invalid {}
    precondition(pages.entries.count == 2 && pages.page.isEmpty)
    let malformed: [Fields] = [["next_page_token": "empty"], ["entries": Array(repeating: row, count: 201)]]
    for bad in malformed {
        do { try pages.apply(bad, token: ""); fatalError("Invalid page") } catch LinkError.invalid {}
        precondition(pages.entries.count == 2)
    }
    try pages.apply(["entries": [row], "next_page_token": "first"], token: "")
    precondition(pages.entries == [item] && pages.page == "first")

    let link = HistoryChannel()
    let resumer = HistoryResumer()
    link.onAttach = {
        let duplicate = try await resumer.resume(item, link: link) { true }
        precondition(duplicate == nil)
    }
    let live = try await resumer.resume(item, link: link) { true }
    link.onAttach = nil
    precondition(live?.conversation == "a" && live?.resumable == true && link.modes == ["attach"])
    link.attachError = LinkError.rejected("not found")
    do { _ = try await resumer.resume(item, link: link) { true }; fatalError() } catch LinkError.rejected {}
    link.attachError = AttachError.notFound
    let stale = try await resumer.resume(item, link: link) { false }
    precondition(stale == nil && link.modes == ["attach", "attach", "attach"])
    link.modes.removeAll()
    link.restoreError = LinkError.timeout
    do { _ = try await resumer.resume(item, link: link) { true }; fatalError() } catch LinkError.timeout {}
    precondition(link.modes == ["attach", "native"])
    link.restoreError = nil
    let restored = try await resumer.resume(item, link: link) { true }
    precondition(restored?.conversation == "a" && restored?.sessionID == "s")
    let mismatches: [Fields] = [
        ["id": " "], ["tool": "codex"], ["live": false], ["conversation": Fields()],
        ["conversation": ["id": "a"]], ["conversation": ["id": "b", "provider": "pi"]],
        ["conversation": ["id": "a", "provider": "codex"]]
    ]
    let valid = link.session
    for invalid in mismatches {
        link.session = valid.merging(invalid) { _, change in change }
        do { _ = try await resumer.resume(item, link: link) { true }; fatalError() } catch LinkError.rejected {}
    }
}

@MainActor private func draftContract() async {
    let link = HistoryChannel()
    let item = RemoteEntry(["id": "s", "tool": "pi", "conversation": ["id": "_pending_s"]])
    let chat = RemoteChat(entry: item, link: link)
    var drafts = ["b": MessageDraft(text: "existing")]
    var key = "pending"
    let save: (String, MessageDraft) -> Void = { drafts[$0] = $1 }
    let read: (String) -> MessageDraft = { drafts[$0] ?? MessageDraft() }
    chat.bindDraft(to: key, read: read, save: save)
    chat.conversationChanged = { [weak chat] id in
        chat?.bindDraft(to: id, temporary: key == "pending" ? key : nil, read: read, save: save)
        key = id
    }
    await chat.load(link)
    chat.message = MessageDraft(text: "unsaved", references: [AgentReference(RemoteEntry(["id": "other", "tool": "pi"]))], files: ["f"])
    link.dispatch(["session_id": "s", "event_seq": "1", "message": ["conversation_id": "a", "seq": "1", "role": 1]])
    precondition(drafts["pending"]?.hasContext == false && drafts["a"]?.text == "unsaved")
    func change(_ id: String, _ sequence: Int) {
        link.dispatch(["session_id": "s", "event_seq": sequence,
                       "updated": ["id": "s", "tool": "pi", "conversation": ["id": id]] as Fields])
    }
    chat.draft = "a edited"
    change("b", 2)
    precondition(drafts["a"]?.text == "a edited" && chat.draft == "existing" && drafts["b"]?.text == "existing")
    chat.draft = "b edited"
    change("a", 3)
    precondition(drafts["b"]?.text == "b edited" && chat.draft == "a edited")
    precondition(chat.message.files == ["f"] && chat.message.references.first?.id == "other")
    chat.draft = "before leaving"
    chat.leave()
    precondition(drafts["a"]?.text == "before leaving")

    let pending = RemoteChat(entry: item, link: link)
    pending.bindDraft(to: "a", temporary: "pending", read: read, save: save)
    precondition(pending.draft == "before leaving" && drafts["a"]?.text == "before leaving")
}
