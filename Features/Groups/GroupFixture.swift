#if DEBUG
import Foundation

/// UI 测试专用的离线群快照，不启动会话或模型。
@MainActor final class GroupFixture {
    private let id = "fixture-group"
    private var revision = 1
    private var profiles: [Fields] = [["tool": "pi", "name": "Piper"]]
    private var posts: [Fields] = []
    private var run = ""

    func call(_ request: Fields) throws -> Fields {
        let action = request.string("action")
        guard action == "list" || request.string("group_id") == id else { throw LinkError.invalid }
        switch action {
        case "edit":
            guard run.isEmpty, request.number("revision") == revision else { throw LinkError.invalid }
            profiles = request.rows("profiles")
            revision += 1
        case "roles":
            guard request.number("revision") == revision, request.string("continue_run_id") == run,
                  !request.rows("role_changes").isEmpty else { throw LinkError.invalid }
            var edited = profiles
            for change in request.rows("role_changes") {
                let tool = change.string("tool")
                guard ["codex", "pi"].contains(tool) else { throw LinkError.invalid }
                var profile = edited.first { $0.string("tool") == tool } ?? ["tool": tool]
                guard profile.string("role") == change.string("previous_role") else { throw LinkError.invalid }
                profile["role"] = change.string("role")
                edited.removeAll { $0.string("tool") == tool }
                edited.append(profile)
            }
            profiles = edited
            revision += 1
        case "send":
            guard request.number("revision") == revision, request.string("continue_run_id") == run,
                  request.flag("allow_listeners"),
                  request["mentions"] as? [String] == ["pi"], !request.string("text").isEmpty else {
                throw LinkError.invalid
            }
            run = request.string("request_id")
            let seq = posts.count + 1
            posts.append(["seq": String(seq), "topic_seq": String(seq), "kind": "question", "author": "human",
                          "request_id": run, "text": request.string("text"), "continues_topic": String(seq - 1),
                          "mentions": ["pi"], "display_names": request.rows("display_names")])
            revision += 1
        case "stop":
            guard request.string("request_id") == run, !run.isEmpty else { throw LinkError.invalid }
            run = ""
            revision += 1
        case "get", "list": break
        default: throw LinkError.invalid
        }
        let room: Fields = ["id": id, "name": "Docklet Circle", "members": ["codex", "pi"],
                            "profiles": profiles, "revision": String(revision), "run_id": run,
                            "stage": run.isEmpty ? (posts.isEmpty ? "idle" : "stopped") : "answer",
                            "speakers": ["pi"], "posts": posts]
        let session: Fields = ["tool": "pi", "session_id": "fixture-pi", "conversation_id": "thread-pi",
                               "title": "Preview Pi", "model": "sample", "cwd": "/workspace/Design", "state": "idle"]
        var response: Fields = ["available": ["codex", "pi"], "sessions": [session]]
        if action == "list" { response["groups"] = [room] }
        else if action != "get" || request.number("revision") != revision { response["group"] = room }
        return response
    }
}
#endif
