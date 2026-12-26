import Foundation

@MainActor private final class GroupLink: ChatChannel {
    var listeners: [String: (Fields) -> Void] = [:]
    var requests: [Fields] = []
    var snapshot: Fields = [
        "id": "test-group-111", "members": ["codex", "claude", "pi"],
        "name": "Synthetic", "revision": "2", "stage": "idle"
    ]

    func call(_ kind: String, _ body: Fields, _ response: String) async throws -> Fields {
        precondition(kind == "agent_group" && response == "agent_group_resp")
        requests.append(body)
        switch body.string("action") {
        case "list":
            return ["available": snapshot["members"] as Any, "groups": [snapshot]]
        case "get":
            if body.number("revision") == snapshot.number("revision") { return ["attachments_supported": true] }
            return ["group": snapshot, "attachments_supported": true]
        case "send":
            if let ids = body["attachment_ids"] as? [String] {
                precondition(ids == ["agf-abc"] && body.string("text").isEmpty)
                snapshot["posts"] = [["seq": "2", "kind": "question", "request_id": body.string("request_id"), "attachments": [
                    ["media_id": "agf-abc", "filename": "test.png"]
                ]] as Fields]
                return ["group": snapshot, "attachments_supported": true]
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
        let link = GroupLink()
        let client = GroupClient()
        await client.refresh(link)
        guard let room = client.rooms.first else { throw LinkError.invalid }
        precondition(room.targets("a@codex.com", selected: []) == [])
        precondition(room.targets("＠Pi，讨论下\n@CODEX", selected: ["pi"]) == ["codex", "pi"])
        precondition(room.targets("@小王", selected: []) == nil)
        precondition(room.targets("@Pi、@Codex", selected: []) == ["codex", "pi"])
        precondition(room.targets("@other", selected: []) == nil)
        var active = link.snapshot
        active["stage"] = "answer"
        active["run_id"] = "demo"
        active["posts"] = [
            ["request_id": "demo", "kind": "question", "mentions": ["codex", "pi"]] as Fields,
            ["request_id": "demo", "kind": "answer", "author": "pi"] as Fields
        ]
        precondition(AgentRoom(fields: active).typing == ["codex"])
        active["stage"] = "review"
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
        precondition(client.attachmentsSupported)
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
}
