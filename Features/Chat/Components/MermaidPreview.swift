import SwiftUI

struct MermaidPreview: View {
    let chart: MermaidDiagram
    let source: String
    @State private var showingSource = false
    @Environment(PreviewRouter.self) private var previews

    private func expand() {
        previews.show("Mermaid") { MermaidReader(chart: chart, source: source) }
    }

    var body: some View {
        let drawing = DiagramDrawing(chart)
        VStack(spacing: 0) {
            if showingSource {
                CodeSnippet(filename: "Mermaid", code: source, query: "")
            } else {
                Button(action: expand) {
                    drawing.canvas
                        .frame(height: min(340, max(120, drawing.size.height)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开预览")
                .accessibilityValue(Text(verbatim: source))
            }
            Divider()
            HStack(spacing: 0) {
                Text(verbatim: "Mermaid").font(.footnote.monospaced().weight(.medium))
                    .foregroundStyle(.secondary).padding(.leading, 12)
                Spacer()
                if showingSource {
                    Button("查看图表", systemImage: "point.3.connected.trianglepath.dotted") { showingSource = false }
                } else {
                    Button("查看源码", systemImage: "chevron.left.forwardslash.chevron.right") { showingSource = true }
                }
                Button("展开预览", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
            }.buttonStyle(PreviewButtonStyle()).padding(.trailing, 6)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(.quaternary, lineWidth: 1) }
        .accessibilityIdentifier("mermaidPreview")
    }
}

private struct MermaidReader: View {
    let chart: MermaidDiagram
    let source: String
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1
    @State private var showingSource = false

    var body: some View {
        Group {
            if showingSource {
                CodeReader(filename: "Mermaid", code: source)
            } else {
                diagram
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if showingSource {
                    Button("查看图表", systemImage: "point.3.connected.trianglepath.dotted") { showingSource = false }
                } else {
                    Button("查看源码", systemImage: "chevron.left.forwardslash.chevron.right") { showingSource = true }
                }
            }
            if !showingSource {
                ToolbarItem(placement: .primaryAction) {
                    Button { zoom = 1 } label: { Text(zoom, format: .percent.precision(.fractionLength(0))) }
                }
            }
        }
    }

    private var diagram: some View {
        let drawing = DiagramDrawing(chart)
        return GeometryReader { geometry in
            let scale = min(4, max(0.2, zoom * magnification))
            ScrollView([.horizontal, .vertical]) {
                drawing.canvas
                    .frame(width: drawing.size.width * scale, height: drawing.size.height * scale)
                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                    .accessibilityLabel(Text(verbatim: source))
            }
            .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in
                state = value.magnification
            }.onEnded { value in
                zoom = min(4, max(0.2, zoom * value.magnification))
            })
        }
    }
}

private struct DiagramDrawing {
    let chart: MermaidDiagram
    let size: CGSize
    let nodes: [CGRect]
    private static let palette: [Color] = [.indigo, .teal, .orange, .pink, .blue, .mint,
                                           .purple, .yellow, .cyan, .red, .green, .brown]

    init(_ chart: MermaidDiagram) {
        self.chart = chart
        let count = chart.nodes.count
        if chart.kind == .pie {
            nodes = []
            size = CGSize(width: 460, height: max(260, CGFloat(count) * 30 + 60))
            return
        }
        if chart.kind == .sequence {
            nodes = (0..<count).map { CGRect(x: 16 + CGFloat($0) * 192, y: 16, width: 160, height: 44) }
            size = CGSize(width: CGFloat(count) * 192, height: 88 + CGFloat(chart.edges.count) * 60)
            return
        }

        // 按入边分层。遇到闭环从尚未排列的第一项继续，保证每轮至少放置一个节点。
        var pending = Array(chart.nodes.indices)
        var ranks: [[Int]] = []
        while !pending.isEmpty {
            let incoming = Set(chart.edges.filter { pending.contains($0.from) }.map(\.to))
            let ready = pending.filter { !incoming.contains($0) }
            let level = ready.isEmpty ? [pending[0]] : ready
            ranks.append(level)
            pending.removeAll { level.contains($0) }
        }
        if chart.reversed { ranks.reverse() }
        let detailed = chart.kind == .classes || chart.kind == .entity
        let width: CGFloat = detailed ? 232 : 154
        let rows = chart.nodes.map { $0.name.split(separator: "\n").count }.max() ?? 1
        let height: CGFloat = detailed ? max(60, CGFloat(rows) * 19 + 20) : 68
        let gap: CGFloat = chart.horizontal ? 118 : 24
        let step = CGSize(width: width + gap, height: height + (chart.horizontal ? 24 : 66))
        let breadth = ranks.map(\.count).max() ?? 1
        size = CGSize(width: CGFloat(chart.horizontal ? ranks.count : breadth) * step.width - gap + 32,
                      height: CGFloat(chart.horizontal ? breadth : ranks.count) * step.height - step.height + height + 32)
        var frames = [CGRect](repeating: .zero, count: count)
        for (rank, ids) in ranks.enumerated() {
            for (item, index) in ids.enumerated() {
                let slot = CGFloat(item) + CGFloat(breadth - ids.count) / 2
                let x = chart.horizontal ? CGFloat(rank) : slot
                let y = chart.horizontal ? slot : CGFloat(rank)
                frames[index] = CGRect(x: 16 + x * step.width, y: 16 + y * step.height, width: width, height: height)
            }
        }
        nodes = frames
    }

    var canvas: some View {
        Canvas { context, viewport in
            let scale = min(viewport.width / size.width, viewport.height / size.height)
            context.translateBy(x: (viewport.width - size.width * scale) / 2, y: (viewport.height - size.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            if chart.kind == .pie {
                pie(&context)
                return
            }
            if chart.kind == .sequence {
                for node in nodes {
                    var line = Path()
                    line.move(to: CGPoint(x: node.midX, y: node.maxY))
                    line.addLine(to: CGPoint(x: node.midX, y: size.height - 16))
                    context.stroke(line, with: .color(.secondary.opacity(0.6)), style: StrokeStyle(dash: [4, 4]))
                }
            }
            for (i, edge) in chart.edges.enumerated() {
                connection(&context, edge, row: i)
            }
            for (i, node) in chart.nodes.enumerated() {
                box(&context, node, frame: nodes[i])
            }
        }
    }

    private func box(_ context: inout GraphicsContext, _ node: MermaidDiagram.Node, frame: CGRect) {
        var outline = Path()
        switch node.shape {
        case .end: break
        case .decision:
            outline.move(to: CGPoint(x: frame.midX, y: frame.minY))
            outline.addLine(to: CGPoint(x: frame.maxX, y: frame.midY))
            outline.addLine(to: CGPoint(x: frame.midX, y: frame.maxY))
            outline.addLine(to: CGPoint(x: frame.minX, y: frame.midY))
            outline.closeSubpath()
        case .database:
            outline.addRoundedRect(in: frame, cornerSize: CGSize(width: 18, height: 10))
            outline.addEllipse(in: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 16))
        case .rounded, .box:
            outline = Path(roundedRect: frame, cornerRadius: node.shape == .rounded ? frame.height / 2 : 10)
        }
        context.fill(outline, with: .color(.indigo.opacity(0.11)))
        context.stroke(outline, with: .color(.indigo.opacity(0.75)), lineWidth: 1.5)
        let text = Text(verbatim: node.name).font(.system(size: node.shape == .end ? 28 : 14, weight: .medium))
        let available = frame.insetBy(dx: node.shape == .decision ? 24 : 8, dy: 4)
        let bounds = context.resolve(text).measure(in: available.size)
        let offset: CGFloat = node.shape == .database ? 6 : 0
        context.draw(text, in: CGRect(x: frame.midX - bounds.width / 2, y: frame.midY - bounds.height / 2 + offset,
                                      width: bounds.width, height: bounds.height))
    }

    private func connection(_ context: inout GraphicsContext, _ edge: MermaidDiagram.Edge, row: Int) {
        let a = nodes[edge.from], b = nodes[edge.to]
        let start: CGPoint, end: CGPoint
        if chart.kind == .sequence {
            let y = 100 + CGFloat(row) * 60
            start = CGPoint(x: a.midX, y: y)
            end = CGPoint(x: b.midX, y: y)
        } else if (chart.horizontal && a.midX != b.midX) || a.midY == b.midY {
            start = CGPoint(x: a.midX < b.midX ? a.maxX : a.minX, y: a.midY)
            end = CGPoint(x: a.midX < b.midX ? b.minX : b.maxX, y: b.midY)
        } else {
            start = CGPoint(x: a.midX, y: a.midY < b.midY ? a.maxY : a.minY)
            end = CGPoint(x: b.midX, y: a.midY < b.midY ? b.minY : b.maxY)
        }
        var line = Path()
        line.move(to: start)
        line.addLine(to: end)
        context.stroke(line, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.5, dash: edge.dashed ? [5, 4] : []))
        if edge.forward { arrow(&context, from: start, to: end) }
        if edge.backward { arrow(&context, from: end, to: start) }
        if !edge.label.isEmpty {
            let text = Text(verbatim: edge.label).font(.system(size: 13, weight: .medium))
            let center = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - (chart.kind == .sequence ? 14 : 0))
            let bounds = context.resolve(text).measure(in: size)
            let frame = CGRect(x: center.x - bounds.width / 2, y: center.y - bounds.height / 2,
                               width: bounds.width, height: bounds.height)
            context.fill(Path(roundedRect: frame.insetBy(dx: -4, dy: -2), cornerRadius: 4),
                         with: .color(Color(uiColor: .secondarySystemGroupedBackground)))
            context.draw(text, at: center)
        }
    }

    private func arrow(_ context: inout GraphicsContext, from: CGPoint, to: CGPoint) {
        let angle = atan2(to.y - from.y, to.x - from.x)
        var head = Path()
        head.move(to: to)
        for delta: CGFloat in [-0.46, 0.46] {
            head.addLine(to: CGPoint(x: to.x - 9 * cos(angle + delta), y: to.y - 9 * sin(angle + delta)))
        }
        head.closeSubpath()
        context.fill(head, with: .color(.secondary))
    }

    private func pie(_ context: inout GraphicsContext) {
        let total = chart.nodes.reduce(0) { $0 + $1.value }
        let center = CGPoint(x: 116, y: size.height / 2 + 12)
        var angle = -90.0
        context.draw(Text(verbatim: chart.title).font(.headline), at: CGPoint(x: 16, y: 16), anchor: .topLeading)
        for (i, slice) in chart.nodes.enumerated() {
            let next = angle + slice.value / total * 360
            var sector = Path()
            sector.move(to: center)
            sector.addArc(center: center, radius: 94, startAngle: .degrees(angle), endAngle: .degrees(next), clockwise: false)
            sector.closeSubpath()
            let color = Self.palette[i]
            context.fill(sector, with: .color(color))
            angle = next
            let y = center.y + CGFloat(2 * i + 1 - chart.nodes.count) * 15
            context.fill(Path(ellipseIn: CGRect(x: 246, y: y - 6, width: 12, height: 12)), with: .color(color))
            let text = Text(verbatim: slice.name + "  " + slice.value.formatted()).font(.system(size: 15, weight: .medium))
            context.draw(text, at: CGPoint(x: 266, y: y), anchor: .leading)
        }
    }
}
