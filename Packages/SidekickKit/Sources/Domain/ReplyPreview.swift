import Foundation

/// 只在已闭合的助手代码块上调用。普通 HTML 文件、引用和用户输入不会获得脚本权限。
enum ReplyPreview {
    case html
    case diagram(MermaidDiagram)

    static func parse(_ language: String, source: String, role: ChatMessage.Role) -> Self? {
        guard role == .assistant, source.utf8.count <= 512 * 1024 else { return nil }
        switch language.lowercased() {
        case "html-preview":
            return source.contains(where: { !$0.isWhitespace }) ? .html : nil
        case "mermaid":
            return MermaidDiagram(source).map(Self.diagram)
        default:
            return nil
        }
    }

    /// 活动页放在独立的 opaque origin 中。只允许内联脚本，不授予同源、弹窗、表单或导航权限。
    static func document(_ source: String, interactive: Bool) -> String {
        let script = interactive ? "'unsafe-inline'" : "'none'"
        let header = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'none'; img-src data: blob:; style-src 'unsafe-inline'; font-src data:; script-src \(script); frame-src 'none'; form-action 'none'; base-uri 'none'">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        """
        guard interactive else { return header + source }
        let escaped = (header + source)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!doctype html><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0}iframe{display:block;width:100%;height:100dvh;border:0}</style>
        <iframe sandbox="allow-scripts" referrerpolicy="no-referrer" srcdoc="\(escaped)"></iframe>
        """
    }
}

/// 仅解析可完整呈现的 Mermaid 子集，遇到不支持的语法整段显示源码，避免丢失关系。
struct MermaidDiagram: Sendable {
    enum Kind: Sendable { case flow, state, sequence, classes, entity, mindmap, pie }
    enum Shape: Sendable { case box, rounded, decision, database, end }
    struct Node: Sendable {
        var name: String
        var shape: Shape = .box
        var value: Double = 0
    }
    struct Edge: Sendable {
        let from: Int
        let to: Int
        var label = ""
        var dashed = false
        var forward = true
        var backward = false
    }
    var kind: Kind
    var title = ""
    var horizontal = false
    var reversed = false
    var nodes: [Node] = []
    var edges: [Edge] = []
    private var indices: [String: Int] = [:]

    init?(_ source: String) {
        guard source.utf8.count <= 16 * 1024 else { return nil }
        let rows = source.split(whereSeparator: \.isNewline).filter {
            !$0.trimmingCharacters(in: .whitespaces).hasPrefix("%%")
        }
        guard let start = rows.first, rows.count <= 128 else { return nil }
        let header = start.trimmingCharacters(in: .whitespaces).split(separator: ";", maxSplits: 1)
        guard let first = header.first else { return nil }
        let words = first.split(whereSeparator: \.isWhitespace)
        guard let mode = words.first else { return nil }
        switch mode {
        case "flowchart", "graph":
            kind = .flow
            guard words.count == 2, ["LR", "RL", "TD", "TB", "BT"].contains(words[1]) else { return nil }
            horizontal = words[1] == "LR" || words[1] == "RL"
            reversed = words[1] == "BT" || words[1] == "RL"
        case "stateDiagram", "stateDiagram-v2": kind = .state
        case "sequenceDiagram": kind = .sequence
        case "classDiagram": kind = .classes
        case "erDiagram": kind = .entity
        case "mindmap": kind = .mindmap; horizontal = true
        case "pie":
            kind = .pie
            var extra = words.dropFirst()
            if extra.first == "showData" { extra = extra.dropFirst() }
            guard extra.isEmpty || extra.first == "title" else { return nil }
            title = extra.dropFirst().joined(separator: " ")
        default: return nil
        }
        guard kind == .flow || kind == .pie || words.count == 1 else { return nil }
        let lines = header.dropFirst().map(String.init) + rows.dropFirst().map(String.init)
        var stack: [(indent: Int, node: Int)] = []
        var group: Int?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.count <= 512 else { return nil }
            switch kind {
            case .flow:
                for part in line.split(separator: ";") {
                    guard flow(String(part).trimmingCharacters(in: .whitespaces)) else { return nil }
                }
            case .sequence:
                if let m = line.wholeMatch(of: /(?:participant|actor)\s+(\w+)(?:\s+as\s+(.+))?/) {
                    _ = index(String(m.1), name: m.2.map(String.init))
                } else if let m = line.wholeMatch(of: /(\w+)\s*(--?>>?)\s*(\w+)\s*:\s*(.+)/), m.1 != m.3 {
                    let a = index(String(m.1)), b = index(String(m.3))
                    edges.append(Edge(from: a, to: b, label: String(m.4), dashed: m.2.hasPrefix("--")))
                } else { return nil }
            case .state:
                guard let m = line.wholeMatch(of: /(\w+|\[\*\])\s*-->\s*(\w+|\[\*\])(?:\s*:\s*(.+))?/) else { return nil }
                let a = m.1 == "[*]" ? index("$start", name: "●", shape: .end) : index(String(m.1))
                let b = m.2 == "[*]" ? index("$end", name: "◉", shape: .end) : index(String(m.2))
                edges.append(Edge(from: a, to: b, label: String(m.3 ?? "")))
            case .classes, .entity:
                if let open = group {
                    if line == "}" { group = nil }
                    else { nodes[open].name += "\n" + line }
                } else if let m = line.wholeMatch(of: /(?:class\s+)?(\w+)\s*\{/) {
                    group = index(String(m.1))
                } else if let m = line.wholeMatch(of: /class\s+(\w+)/) {
                    _ = index(String(m.1))
                } else if let m = line.wholeMatch(of: /(\w+)\s+([|<>o*{}.\-]+)\s+(\w+)(?:\s*:\s*(.+))?/),
                          m.2.contains("--") || m.2.contains("..") {
                    let a = index(String(m.1)), b = index(String(m.3))
                    let label = [String(m.2), String(m.4 ?? "")].filter { !$0.isEmpty }.joined(separator: " ")
                    edges.append(Edge(from: a, to: b, label: label, dashed: m.2.contains(".."),
                                      forward: m.2.hasSuffix(">"), backward: m.2.hasPrefix("<")))
                } else { return nil }
            case .mindmap:
                let depth = raw.prefix(while: \.isWhitespace).count
                while let last = stack.last, last.indent >= depth { stack.removeLast() }
                guard !stack.isEmpty || nodes.isEmpty else { return nil }
                let node = index(String(nodes.count), name: Self.label(line), shape: .rounded)
                if let parent = stack.last { edges.append(Edge(from: parent.node, to: node, forward: false)) }
                stack.append((depth, node))
            case .pie:
                if line.hasPrefix("title "), title.isEmpty { title = String(line.dropFirst(6)) }
                else if let m = line.wholeMatch(of: /"([^"]+)"\s*:\s*(\d+(?:\.\d+)?)/),
                        let value = Double(m.2), value.isFinite {
                    nodes.append(Node(name: String(m.1), value: value))
                } else { return nil }
            }
            guard nodes.count <= 40, edges.count <= 64 else { return nil }
        }
        guard group == nil, !nodes.isEmpty, edges.allSatisfy({ $0.from != $0.to }) else { return nil }
        if kind == .pie {
            let total = nodes.reduce(0) { $0 + $1.value }
            guard total > 0, total.isFinite, nodes.count <= 12 else { return nil }
        }
    }

    private mutating func index(_ key: String, name: String? = nil, shape: Shape = .box) -> Int {
        if let i = indices[key] {
            if let name { nodes[i] = Node(name: name, shape: shape) }
            return i
        }
        indices[key] = nodes.count
        nodes.append(Node(name: name ?? key, shape: shape))
        return nodes.count - 1
    }

    private static func label(_ token: String) -> String {
        if let i = token.firstIndex(where: { "[({".contains($0) }) {
            return token[i...].trimmingCharacters(in: CharacterSet(charactersIn: "[](){}\" "))
        }
        return token
    }

    private mutating func flow(_ line: String) -> Bool {
        var remaining = line[...]
        var last: Int?
        var arrow = "", label = ""
        repeat {
            guard let node = remaining.prefixMatch(of: /(\w+)(\[[^\]]+\]|\(\([^)]+\)\)|\([^)]+\)|\{[^}]+\})?/) else { return false }
            let token = String(node.2 ?? "")
            let shape: Shape = token.hasPrefix("[(") ? .database : token.hasPrefix("(") ? .rounded :
                token.hasPrefix("{") ? .decision : .box
            let current = index(String(node.1), name: token.isEmpty ? nil : Self.label(token), shape: shape)
            if let last {
                edges.append(Edge(from: last, to: current, label: label, dashed: arrow.contains("."),
                                  forward: arrow.hasSuffix(">"), backward: arrow.hasPrefix("<")))
            }
            remaining = remaining[node.range.upperBound...]
            if remaining.isEmpty { break }
            guard let m = remaining.prefixMatch(of: /\s*(<-->|-->|---|-\.->|==>)\s*(?:\|([^|]+)\|\s*)?/) else { return false }
            remaining = remaining[m.range.upperBound...]
            guard !remaining.isEmpty else { return false }
            last = current
            arrow = String(m.1)
            label = String(m.2 ?? "")
        } while !remaining.isEmpty
        return true
    }
}
