import Foundation

@main struct SessionIDsContract {
    static func main() {
        var ids = SessionIDs()
        precondition(ids.rawValue == "[]" && SessionIDs(rawValue: ids.rawValue) == ids)
        ids.toggle("recovery")
        precondition(ids.rawValue == #"["recovery"]"#)
        ids.toggle("layout")
        precondition(ids.rawValue == #"["layout","recovery"]"#)
        guard var restored = SessionIDs(rawValue: ids.rawValue) else { preconditionFailure("会话标识未恢复") }
        precondition(restored == ids && restored.contains("layout"))
        restored.toggle("layout")
        precondition(!restored.contains("layout") && restored.contains("recovery"))
        restored.toggle("recovery")
        precondition(restored == SessionIDs())

        var remote = SessionIDs()
        remote.toggle("e/x9+Q==")
        precondition(remote.rawValue == #"["e/x9+Q=="]"# && SessionIDs(rawValue: remote.rawValue) == remote)
        remote.toggle("")
        remote.toggle(" x")
        precondition(remote.rawValue == #"["e/x9+Q=="]"#)

        for raw in ["", "layout", "layout,recovery", #""layout""#, #"["layout","layout"]"#,
                    #"[""]"#, #"["a b"]"#, #"["a\nb"]"#, #"[null]"#, "[123]", "{}",
                    #"["recovery","layout"]"#, #"["layout",]"#, #"["layout"]x"#] {
            precondition(SessionIDs(rawValue: raw) == nil, "无效数据不应写入会话列表")
        }

        let keys = Set(SessionIDs.Key.allCases.map(\.rawValue))
        precondition(keys.count == 4)
        precondition(keys.isDisjoint(with: ["demo.pinned", "demo.archived", "docklet.remote.stars", "docklet.remote.archive"]))
        print("会话置顶、归档及当前格式校验通过")
    }
}
