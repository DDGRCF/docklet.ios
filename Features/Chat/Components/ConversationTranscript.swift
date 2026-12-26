import Foundation

/// 统一正文、查找、复制和引用看到的文本。同步游标、离线副本仍使用原始消息。
struct ConversationTranscript {
    private(set) var messages: [ChatMessage] = []
    private(set) var tasks: [String: GroupTaskPrompt] = [:]
    private(set) var latestAnswer: String?

    init(_ source: [ChatMessage]) {
        var current: GroupTaskPrompt?
        messages.reserveCapacity(source.count)
        for message in source {
            var row = message
            switch message.role {
            case .user:
                current = nil
                // 只收完整的工作站输入。图片块不参与正文解析，仍保留原来的预览入口。
                let text = message.blocks.compactMap { block -> String? in
                    if case let .text(value) = block { return value }
                    return nil
                }
                if text.count == 1, message.blocks.allSatisfy(Self.isInput),
                   let prompt = GroupTaskPrompt(text: text[0]) {
                    current = prompt
                    tasks[message.id] = prompt
                    row = ChatMessage(id: message.id, role: .user, blocks: message.blocks.map { block in
                        if case .text = block { return .text(prompt.summary) }
                        return block
                    })
                }
            case .assistant:
                if let current {
                    // 时间线已将 Markdown 围栏拆为代码块。只隐藏独立请求，保留带解释的示例。
                    let single = message.blocks.filter { block in
                        switch block {
                        case .detail: false
                        case let .text(text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        default: true
                        }
                    }.count == 1
                    var first = true
                    let blocks = message.blocks.compactMap { block -> ChatMessage.Block? in
                        if single, case let .code(language, source) = block,
                           ["json", NSLocalizedString("代码", comment: "")].contains(language),
                           GroupTaskPrompt.isLookupCommand(source) { return nil }
                        guard first, case let .text(text) = block else { return block }
                        if single && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                        first = false
                        if !single && GroupTaskPrompt.isLookupCommand(text) { return block }
                        let body = current.publicReply(text)
                        return body.isEmpty ? nil : .text(body)
                    }
                    guard !blocks.isEmpty else { continue }
                    row = ChatMessage(id: message.id, role: .assistant, blocks: blocks)
                }
                latestAnswer = message.id
            case .tool, .system: break
            }
            messages.append(row)
        }
    }

    private static func isInput(_ block: ChatMessage.Block) -> Bool {
        switch block {
        case .text, .media: true
        case .code, .detail: false
        }
    }
}
