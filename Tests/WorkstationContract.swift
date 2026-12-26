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
    let link = DesktopChannel()
    let desktop = DesktopCandidates(link: link)
    let row: Fields = ["tool": "pi", "cwd": "/work", "title": "A sample", "conversation": ["id": "c"]]
    func offer(_ mode: String, token: String = "ticket") -> Fields {
        ["token": token, "entry": row, "mode": mode]
    }
    link.reply = ["candidates": [offer("wait"), offer("view"), offer("unknown", token: "other")]]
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
    link.reply = ["session": ["id": "s", "tool": "pi", "backend": 3] as Fields]
    guard case let .opened(entry) = try await desktop.request(next, claim: true) else { fatalError() }
    precondition(!entry.isDesktop && !entry.terminal && link.actions.last == "claim")
    link.reply = ["session": ["id": "desktop:t", "tool": "pi", "backend": 1] as Fields]
    guard let attach = DesktopOffer(offer("attach")),
          case let .opened(term) = try await desktop.request(attach, claim: true) else { fatalError() }
    precondition(term.isDesktop && term.terminal)

    var page = DesktopTranscript()
    func message(_ id: Int, _ role: Int) -> Fields {
        ["seq": String(id), "id": "m\(id)", "role": role, "parts": [["text": ["text": "demo"]]]]
    }
    try page.apply(["messages": [message(3, 4), message(4, 2)], "has_more": true], conversation: "c")
    let request = try page.request(for: next.entry)
    precondition(request.string("before_seq") == "3" && request.object("anchor").string("message_id") == "m3")
    try page.apply(["messages": [message(1, 1), message(2, 3), message(4, 2)]], conversation: "c")
    precondition(page.lines.map(\.id) == [1, 4] && !page.more)
    try page.apply(["messages": [message(2, 2)], "reset_reason": 2], conversation: "c")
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
