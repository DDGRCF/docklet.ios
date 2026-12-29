import Foundation

/// 只替换光标左侧的有效词，保留其后的正文和中文标点。
struct ComposerToken: Equatable {
    let command: Bool
    let query: String
    let prefix: String
    let trailing: String

    init?(_ draft: String, cursor: Int? = nil) {
        let offset = cursor ?? draft.utf16.count
        guard offset >= 0, offset <= draft.utf16.count,
              let end = Range(NSRange(location: offset, length: 0), in: draft)?.lowerBound else { return nil }
        let head = draft[..<end]
        guard let start = head.lastIndex(where: { $0 == "@" || $0 == "＠" }) ?? (head.first == "/" ? head.startIndex : nil) else { return nil }
        let before = head[..<start]
        if let c = before.last, c.isASCII && (c.isLetter || c.isNumber || "_./-@".contains(c)) { return nil }
        let line = head.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        guard !line.trimmingCharacters(in: .whitespaces).hasPrefix(">"),
              before.filter({ $0 == "\u{60}" }).count.isMultiple(of: 2) else { return nil }
        let suffix = head[head.index(after: start)...]
        guard suffix.count <= 128, !suffix.contains(where: { $0.isWhitespace }),
              head[start] != "/" || !suffix.contains("/") else { return nil }
        command = head[start] == "/"
        query = String(suffix)
        prefix = String(before)
        trailing = String(draft[end...])
    }

    func inserting(_ value: String) -> String {
        let token = command ? (value.hasPrefix("/") ? value : "/" + value) : "@" + value
        return prefix + token + " " + trailing
    }

    func matches(_ label: String) -> Bool {
        var needle = query.lowercased()[...]
        for char in label.lowercased() where needle.first == char { needle.removeFirst() }
        return needle.isEmpty
    }
}

/// 一个浮层，按当前事实重新计算。消失的候选不会排队，审批只出现在导航区。
struct ComposerPresentation: Equatable {
    enum Overlay: Equatable { case none, suggestions, paste, latest, compact }
    var active = true
    var following = true
    var suggestions = false
    var hasContext = false
    var hasRequest = false
    var transferring = false
    var pasteAvailable = false
    var running = false
    var usage: Int?
    var dismissed = false

    var overlay: Overlay {
        guard active else { return .none }
        if suggestions { return .suggestions }
        if !following { return .latest }
        guard !hasRequest, !transferring, !hasContext else { return .none }
        if pasteAvailable { return .paste }
        guard !running, !dismissed, let usage, (85...100).contains(usage) else { return .none }
        return .compact
    }
}
