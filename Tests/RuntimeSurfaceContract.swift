import Foundation

@main enum RuntimeSurfaceContract {
    static func main() {
        let id = "0123456789abcdef0123456789abcdef"
        let nodes: [Fields] = [
            ["id": "root", "component": "Column", "children": ["heading", "scope", "branch", "run"]],
            ["id": "heading", "component": "Text", "variant": "h2", "text": "测试计划"],
            ["id": "scope", "component": "ChoicePicker", "label": "测试范围", "value": ["path": "/scope"],
             "variant": "multipleSelection", "options": [["value": "chat", "label": "对话"], ["value": "files", "label": "附件"]]],
            ["id": "branch", "component": "TextField", "label": "分支", "value": ["path": "/branch"]],
            ["id": "runLabel", "component": "Text", "text": "提交"],
            ["id": "run", "component": "Button", "child": "runLabel",
             "action": ["event": ["name": "plan", "context": ["scope": ["path": "/scope"], "branch": ["path": "/branch"]]] as Fields]]
        ]
        let questions: [Fields] = [
            ["id": "scope", "question": "测试范围", "multi_select": true,
             "options": [["id": "chat", "label": "对话"], ["id": "files", "label": "附件"]]],
            ["id": "branch", "question": "分支", "allow_custom_answer": true],
            ["id": "_action", "question": "测试计划", "options": [["id": "run", "label": "提交"]]]
        ]
        func request(_ rows: [Fields]) -> Fields {
            let messages: [Fields] = [
                ["version": "v0.9.1", "createSurface": ["surfaceId": id,
                 "catalogId": "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"]],
                ["version": "v0.9.1", "updateComponents": ["surfaceId": id, "components": rows] as Fields]
            ]
            let detail: Fields = ["dockletDeadlineMs": 10_000, "isBlocking": false, "a2ui": messages]
            guard let json = try? JSONSerialization.data(withJSONObject: detail) else { fatalError("测试样本编码失败") }
            return ["tool_name": "docklet.a2ui", "request_id": "docklet-ui-" + id + "-1", "kind": 2,
                    "detail": String(decoding: json, as: UTF8.self), "questions": questions]
        }
        let valid = request(nodes)
        guard let form = RuntimeSurface(valid) else { fatalError("拒绝了合法表单") }
        let choices: [String: Set<String>] = ["scope": ["files", "chat"]]
        let custom = ["branch": "main"]
        let answers = form.answers("run", selections: choices, custom: custom, now: 9_999)
        precondition(answers?.count == 3)
        precondition(answers?[0]["selected_values"] as? [String] == ["chat", "files"])
        precondition(answers?[1].string("custom_text") == "main")
        precondition(answers?[2].string("question_id") == "_action" && answers?[2]["selected_values"] as? [String] == ["run"])
        precondition(form.answers("unknown", selections: choices, custom: custom, now: 1) == nil)
        precondition(form.answers("run", selections: choices, custom: custom, now: 10_000) == nil)
        precondition(form.answers("run", selections: choices, custom: [:], now: 1) == nil)
        precondition(form.answers("run", selections: ["scope": ["invalid"]], custom: custom, now: 1) == nil)
        precondition(form.answers("run", selections: choices, custom: ["branch": String(repeating: "字", count: 1400)], now: 1) == nil)
        let invalidRequests: [(String, Any)] = [("tool_name", "shell"), ("request_id", "docklet-ui-fake-1"),
                             ("kind", 1), ("resolved", true), ("detail", String(repeating: "a", count: 41_000))]
        for (key, value) in invalidRequests {
            var bad = valid
            bad[key] = value
            precondition(RuntimeSurface(bad) == nil)
        }
        let invalidNodes: [(Int, String, Any)] = [(1, "component", "WebView"), (1, "id", "branch"), (1, "script", "bad"),
                                    (2, "variant", "mutuallyExclusive"), (3, "value", ["path": "/other"]),
                                    (4, "text", "同意授权"), (5, "action", ["event": ["name": "plan"]])]
        for (index, key, value) in invalidNodes {
            var bad = nodes
            bad[index][key] = value
            precondition(RuntimeSurface(request(bad)) == nil)
        }
        precondition(RuntimeSurface(request(nodes + [["component": "Divider", "id": "unused"]])) == nil)
    }
}
