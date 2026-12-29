import Foundation

func replyPreviewContract() {
    let source = #"<button onclick="this.hidden=true">x & y</button></iframe><script>1</script>"#
    let partial = "~~~html-preview\n" + source
    let pending = ChatMessage.Block.splitFences(partial)
    guard case .text = pending.first else { preconditionFailure("未闭合围栏不应生成预览") }
    let complete = ChatMessage.Block.splitFences(partial + "\n~~~")
    guard case let .code(language, code) = complete.first,
          case .html = ReplyPreview.parse(language, source: code, role: .assistant) else {
        preconditionFailure("助手 HTML 围栏应生成预览")
    }
    for role: ChatMessage.Role in [.user, .system, .tool] {
        precondition(ReplyPreview.parse(language, source: code, role: role) == nil)
    }
    for language in ["html", "html-preview test", "svg", "text/html"] {
        precondition(ReplyPreview.parse(language, source: code, role: .assistant) == nil)
    }
    precondition(ReplyPreview.parse("html-preview", source: "  ", role: .assistant) == nil)
    precondition(ReplyPreview.parse("html-preview", source: String(repeating: "x", count: 524289), role: .assistant) == nil)
    let passive = ReplyPreview.document(code, interactive: false)
    precondition(passive.contains("script-src 'none'") && passive.hasSuffix(source))
    let live = ReplyPreview.document(code, interactive: true)
    precondition(live.contains("sandbox=\"allow-scripts\"") && !live.contains("allow-same-origin"))
    precondition(live.contains("connect-src 'none'") && live.contains("frame-src 'none'"))
    precondition(live.contains("&lt;/iframe&gt;&lt;script&gt;") && live.contains("x &amp; y"))
    precondition(live.components(separatedBy: "</iframe>").count == 2)
    let samples: [(String, MermaidDiagram.Kind, Int, Int)] = [
        ("flowchart LR; A[开始] -->|是| B{继续}; B <--> C[(存储)]", .flow, 3, 2),
        ("sequenceDiagram\nparticipant A as App\nA->>B: hello\nB-->>A: ok", .sequence, 2, 2),
        ("stateDiagram-v2\n[*] --> Open\nOpen --> [*] : finish", .state, 3, 2),
        ("classDiagram\nclass Base {\n+String id\n}\nBase <|-- Item", .classes, 2, 1),
        ("erDiagram\nACCOUNT ||--o{ ORDER : creates", .entity, 2, 1),
        ("mindmap\n  root((仓库))\n    代码\n    文档", .mindmap, 3, 2),
        ("pie showData title 状态\n\"完成\" : 2\n\"处理中\" : 1.5", .pie, 2, 0)
    ]
    for (value, kind, nodes, edges) in samples {
        guard case let .diagram(chart) = ReplyPreview.parse("mermaid", source: value, role: .assistant) else {
            preconditionFailure("未解析出 \(kind)")
        }
        precondition(chart.kind == kind && chart.nodes.count == nodes && chart.edges.count == edges)
    }
    let flow = MermaidDiagram(samples[0].0)
    precondition(flow?.nodes.last?.shape == .database && flow?.edges.last?.backward == true)
    precondition(flow?.edges.first?.label == "是")
    for invalid in ["", "gantt\nfoo", "pie\n\"empty\" : 0", "flowchart TD\nA -->", "flowchart LR\nA ~~ B",
                    "classDiagram\nclass A {", "sequenceDiagram\nA->>A: self",
                    "graph TD\n" + (1...41).map { "A\($0)" }.joined(separator: "\n")] {
        precondition(MermaidDiagram(invalid) == nil)
    }
}
