import Foundation

/// 只解码工作站运行请求，消息正文和网页没有进入表单解析的入口。
struct RuntimeSurface: Equatable {
    enum Component: Equatable {
        case text(String, String)
        case divider
        case field(String, String, multiple: Bool, options: [Option])
    }

    struct Option: Identifiable, Equatable {
        let id, label: String
    }

    let requestID: String
    let deadline: Int
    let components: [Component]
    let buttons: [Option]

    static func claims(_ request: Fields) -> Bool {
        request.string("tool_name") == "docklet.a2ui" || request.string("request_id").hasPrefix("docklet-ui-")
    }

    private static func validID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]{0,47}/#) != nil
    }

    private static func valid(_ text: String, bytes: Int) -> Bool {
        text.utf8.count <= bytes && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func text(_ node: Fields) -> Component? {
        let value = node.string("text")
        let variant = node["variant"] == nil ? "body" : node.string("variant")
        guard node.string("component") == "Text", valid(value, bytes: 2048),
              Set(node.keys).isSubset(of: ["id", "component", "text", "variant"]),
              ["body", "caption", "h2"].contains(variant) else { return nil }
        return .text(value, variant)
    }

    private static func field(_ node: Fields, question: Fields) -> Component? {
        let id = node.string("id")
        let label = node.string("label")
        guard question.string("id") == id, valid(label, bytes: 256), question.string("question") == label,
              node["value"] as? [String: String] == ["path": "/" + id] else { return nil }
        if node.string("component") == "TextField" {
            guard node.count == 4, question.rows("options").isEmpty, question.flag("allow_custom_answer"),
                  !question.flag("multi_select") else { return nil }
            return .field(id, label, multiple: false, options: [])
        }
        let variant = node["variant"] == nil ? "mutuallyExclusive" : node.string("variant")
        let multiple = variant == "multipleSelection"
        let declared = question.rows("options")
        let rows = node.rows("options")
        guard node.string("component") == "ChoicePicker",
              Set(node.keys).isSubset(of: ["id", "component", "label", "value", "options", "variant"]),
              multiple || variant == "mutuallyExclusive", question.flag("multi_select") == multiple,
              !question.flag("allow_custom_answer"), (1...24).contains(rows.count), declared.count == rows.count
        else { return nil }
        var options: [Option] = []
        for (row, expected) in zip(rows, declared) {
            let value = row.string("value")
            let caption = row.string("label")
            guard row.count == 2, valid(value, bytes: 96), valid(caption, bytes: 256),
                  !options.contains(where: { $0.id == value }),
                  value == expected.string("id"), caption == expected.string("label") else { return nil }
            options.append(Option(id: value, label: caption))
        }
        return .field(id, label, multiple: multiple, options: options)
    }

    init?(_ request: Fields) {
        let detail = request.string("detail")
        let id = request.string("request_id")
        guard request.number("kind") == 2, request.string("tool_name") == "docklet.a2ui",
              !request.flag("resolved"), detail.utf8.count <= 40_960,
              let envelope = try? JSONSerialization.jsonObject(with: Data(detail.utf8)) as? Fields,
              let deadline = envelope["dockletDeadlineMs"] as? Int, deadline > 0,
              envelope["isBlocking"] as? Bool == false, envelope.count == 3 else { return nil }
        let messages = envelope.rows("a2ui")
        guard messages.count == 2, messages.allSatisfy({ $0.count == 2 && $0.string("version") == "v0.9.1" }) else { return nil }
        let start = messages[0].object("createSurface")
        let update = messages[1].object("updateComponents")
        let surface = start.string("surfaceId")
        let prefix = "docklet-ui-\(surface)-"
        guard start.count == 2, update.count == 2, update.string("surfaceId") == surface,
              start.string("catalogId") == "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json",
              surface.wholeMatch(of: #/[0-9a-f]{32}/#) != nil, id.hasPrefix(prefix),
              let revision = UInt32(id.dropFirst(prefix.count)), revision > 0, id == prefix + String(revision) else { return nil }

        let rows = update.rows("components")
        guard (1...64).contains(rows.count) else { return nil }
        var nodes: [String: Fields] = [:]
        for row in rows {
            let key = row.string("id")
            guard Self.validID(key), nodes[key] == nil else { return nil }
            nodes[key] = row
        }

        let questions = request.rows("questions")
        guard let root = nodes.removeValue(forKey: "root"), root.count == 3, root.string("component") == "Column",
              let order = root["children"] as? [String], order.count <= nodes.count,
              (1...13).contains(questions.count), let action = questions.last, action.string("id") == "_action",
              !action.flag("multi_select"), !action.flag("allow_custom_answer") else { return nil }
        let declaredButtons = action.rows("options")
        guard (1...4).contains(declaredButtons.count) else { return nil }

        var items: [Component] = []
        var bindings: [String: [String: String]] = [:]
        var buttons: [Option] = []
        var hasTitle = false
        for key in order {
            guard let node = nodes.removeValue(forKey: key) else { return nil }
            let type = node.string("component")
            guard buttons.isEmpty || type == "Button" else { return nil }
            switch type {
            case "Text":
                guard let value = Self.text(node) else { return nil }
                items.append(value)
                hasTitle = true
            case "Divider":
                guard node.count == 2 else { return nil }
                items.append(.divider)
            case "ChoicePicker", "TextField":
                guard bindings.count < questions.count - 1,
                      let field = Self.field(node, question: questions[bindings.count]) else { return nil }
                bindings[key] = ["path": "/" + key]
                items.append(field)
            case "Button":
                let action = node.object("action")
                let event = action.object("event")
                guard node.count == 4, buttons.count < declaredButtons.count,
                      let child = nodes.removeValue(forKey: node.string("child")),
                      case let .text(label, _)? = Self.text(child), Self.valid(label, bytes: 96),
                      action.count == 1, event.count == 2, Self.validID(event.string("name")),
                      event["context"] as? [String: [String: String]] == bindings,
                      declaredButtons[buttons.count].string("id") == key,
                      declaredButtons[buttons.count].string("label") == label else { return nil }
                buttons.append(Option(id: key, label: label))
            default: return nil
            }
        }
        guard nodes.isEmpty, hasTitle, bindings.count == questions.count - 1,
              buttons.count == declaredButtons.count else { return nil }
        self.requestID = id
        self.deadline = deadline
        self.buttons = buttons
        components = items
    }

    func answers(_ button: String, selections: [String: Set<String>], custom: [String: String],
                 now: Int) -> [Fields]? {
        guard now < deadline, buttons.contains(where: { $0.id == button }) else { return nil }
        var result: [Fields] = []
        for case let .field(id, _, multiple, options) in components {
            if options.isEmpty {
                guard let text = custom[id], Self.valid(text, bytes: 4096) else { return nil }
                result.append(["question_id": id, "custom_text": text])
            } else {
                let chosen = selections[id] ?? []
                let values = options.map(\.id).filter { chosen.contains($0) }
                guard values.count == chosen.count, !values.isEmpty, multiple || values.count == 1 else { return nil }
                result.append(["question_id": id, "selected_values": values])
            }
        }
        result.append(["question_id": "_action", "selected_values": [button]])
        return result
    }
}
