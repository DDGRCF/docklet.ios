import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// 群消息、流式正文和旁白共用时间线的围栏判定，未闭合内容始终为正文。
struct ReplyProse: View {
    let source: String
    var decorate: ((AttributedString) -> AttributedString)? = nil

    var body: some View {
        let blocks = ChatMessage.Block.splitFences(source)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { i in
                switch blocks[i] {
                case let .code(language, value):
                    ReplyCode(language: language, source: value, role: .assistant)
                case let .text(text):
                    MessageProse(source: text, term: "", decorate: decorate)
                default: EmptyView()
                }
            }
        }
    }
}

struct ReplyCode: View {
    let language: String
    let source: String
    let role: ChatMessage.Role
    var query = ""

    var body: some View {
        if query.isEmpty, let preview = ReplyPreview.parse(language, source: source, role: role) {
            switch preview {
            case .html: HTMLPreview(source: source).id(source)
            case let .diagram(chart): MermaidPreview(chart: chart, source: source).id(source)
            }
        } else {
            CodeSnippet(filename: language, code: source, query: query)
        }
    }
}

private struct HTMLExport: FileDocument {
    static let readableContentTypes = [UTType.html]
    let data: Data

    init(_ source: String) { data = Data(source.utf8) }
    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// 列表和大预览共享这一页。路由持有它，消息行重排时不会销毁正在交互的网页。
@MainActor @Observable private final class HTMLSession {
    let id = UUID()
    var page: WebDocumentCover?

    func stop() {
        page?.view.stopLoading()
        page = nil
    }
}

private struct HTMLPreview: View {
    let source: String
    @Environment(PreviewRouter.self) private var previews
    @State private var session = HTMLSession()
    @State private var visible = false

    private func expand() {
        previews.show("HTML") { HTMLReader(source: source, session: session) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HTMLSurface(source: source, session: session, visible: visible)
                .containerRelativeFrame(.vertical) { height, _ in min(360, max(64, height * 0.6 - 44)) }
                .clipped()
                .overlay {
                    if previews.activeHTML != session.id {
                        Button(action: expand) { Color.clear.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("展开预览")
                    }
                }
            Divider()
            HStack(spacing: 0) {
                HTMLInteractionButton(session: session)
                    .buttonStyle(.plain).foregroundStyle(SidekickStyle.accent)
                    .lineLimit(1).frame(minHeight: 44).padding(.leading, 6)
                    .accessibilityIdentifier("htmlInteract")
                Spacer(minLength: 0)
                Button("查看源码", systemImage: "chevron.left.forwardslash.chevron.right") {
                    previews.show("HTML") { CodeReader(filename: "HTML", code: source) }
                }
                CopyCodeButton(code: source)
                HTMLExportButton(source: source)
                Button("展开预览", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(PreviewButtonStyle())
            .padding(.horizontal, 6)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
        .clipShape(.rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(.quaternary, lineWidth: 1) }
        .accessibilityIdentifier("htmlPreview")
        .onScrollVisibilityChange(threshold: 0.02) { visible = $0 }
        .onChange(of: visible) { _, onScreen in
            if !onScreen { releaseIfUncovered() }
        }
        .onDisappear { releaseIfUncovered() }
        .onChange(of: previews.isPresenting) { _, active in
            if !active && !visible { releaseIfUncovered() }
        }
        .onChange(of: previews.activeHTML) { _, current in
            if current != session.id { session.stop() }
        }
    }

    private func releaseIfUncovered() {
        guard !previews.isPresenting else { return }
        if previews.activeHTML == session.id { previews.activeHTML = nil }
        session.stop()
    }
}

private struct HTMLReader: View {
    let source: String
    let session: HTMLSession
    @State private var showingSource = false

    var body: some View {
        Group {
            if showingSource {
                CodeReader(filename: "HTML", code: source)
            } else {
                HTMLSurface(source: source, session: session, visible: true, expanded: true)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !showingSource {
                    HTMLInteractionButton(session: session)
                    CopyCodeButton(code: source)
                }
                Toggle(isOn: $showingSource) {
                    Label("查看源码", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .toggleStyle(.button)
                HTMLExportButton(source: source)
            }
        }
    }
}

private struct HTMLInteractionButton: View {
    let session: HTMLSession
    @Environment(PreviewRouter.self) private var previews

    var body: some View {
        let interactive = previews.activeHTML == session.id
        Button {
            if interactive {
                previews.activeHTML = nil
                session.stop()
            } else { previews.activeHTML = session.id }
        } label: {
            if interactive { Label("结束交互", systemImage: "stop.circle") }
            else { Label("交互预览", systemImage: "hand.tap") }
        }
    }
}

private struct HTMLExportButton: View {
    let source: String
    @State private var exporting = false
    @State private var error: String?

    var body: some View {
        Button("另存 HTML", systemImage: "square.and.arrow.down") { exporting = true }
            .fileExporter(isPresented: $exporting, document: HTMLExport(source), contentType: .html,
                          defaultFilename: "Preview.html") { result in
                if case let .failure(issue) = result { error = issue.localizedDescription }
            }
            .alert("另存 HTML", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("关闭") { error = nil }
            } message: { Text(error ?? "") }
    }
}

/// 展开只改变展示尺寸。只有明确选择交互的卡片才通过隔离网页执行内联脚本。
private struct HTMLSurface: View {
    let source: String
    let session: HTMLSession
    let visible: Bool
    var expanded = false
    @Environment(PreviewRouter.self) private var previews
    @Environment(\.scenePhase) private var scene
    @State private var snapshot: UIImage?
    @State private var snapshotSize: CGSize = .zero
    @State private var readOnlyPage: WebDocumentCover?
    @State private var failed = false

    private var live: Bool { visible && (expanded ? previews.phase == .active : scene == .active && !previews.isPresenting) }
    private var interactive: Bool { previews.activeHTML == session.id }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if live, interactive, let page = session.page {
                    LiveDocument(page: page)
                } else if live, !interactive, let readOnlyPage {
                    LiveDocument(page: readOnlyPage)
                } else if let snapshot {
                    Image(uiImage: snapshot).resizable().scaledToFit()
                } else if failed {
                    Label("预览不可用", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: live && !interactive ? geometry.size : .zero) {
                let size = geometry.size
                guard live, !interactive, !expanded, size.width > 0, size.height > 0 else { return }
                if snapshot != nil, snapshotSize == size { return }
                do {
                    try await Task.sleep(for: .milliseconds(200))
                    let image = try await WebDocumentCover.render(source, size: size)
                    try Task.checkCancellation()
                    snapshot = image
                    snapshotSize = size
                    failed = false
                } catch { if !Task.isCancelled { failed = true } }
            }
        }
        .onChange(of: visible) { _, onScreen in
            if !onScreen { snapshot = nil }
        }
        .task(id: live && expanded && !interactive) {
            guard live, expanded, !interactive, readOnlyPage == nil else { return }
            do {
                let page = try await WebDocumentCover.readOnly(source)
                try Task.checkCancellation()
                readOnlyPage = page
            } catch { if !Task.isCancelled { failed = true } }
        }
        .task(id: live && interactive) {
            guard live, interactive, session.page == nil else { return }
            do {
                let current = try await WebDocumentCover.interactive(source)
                try Task.checkCancellation()
                guard interactive else { current.view.stopLoading(); return }
                session.page = current
            } catch {
                if !Task.isCancelled, interactive {
                    failed = true
                    previews.activeHTML = nil
                }
            }
        }
    }
}

struct PreviewButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .foregroundStyle(SidekickStyle.accent)
            .opacity(configuration.isPressed ? 0.45 : 1)
    }
}

/// 在列表和全屏之间转移同一 WebView，避免丢失网页内的编辑状态。
private struct LiveDocument: UIViewRepresentable {
    let page: WebDocumentCover
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        page.view.frame = container.bounds
        container.addSubview(page.view)
        page.view.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        // 新宿主可能已经接管网页，此时旧容器中没有子视图。
        guard let view = uiView.subviews.first as? WKWebView else { return }
        view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        view.removeFromSuperview()
    }
}
