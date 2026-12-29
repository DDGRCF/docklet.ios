import SwiftUI
import WebKit

/// 附件只提供阅读与查看源码。Markdown 中的代码围栏和链接不触发聊天里的预览动作。
struct ReadableDocument: View {
    let url: URL
    let format: DocumentFormat
    let sourceMode: Bool
    @State private var document: DocumentText?
    @State private var failed = false

    var body: some View {
        Group {
            if let document {
                VStack(spacing: 0) {
                    if document.truncated {
                        Text("已达到文件预览上限。").font(.footnote).foregroundStyle(.secondary).padding(8)
                    }
                    if sourceMode || format == .text {
                        SelectableSource(text: document.text)
                    } else if format == .markdown {
                        markdown(document.text)
                    } else if document.truncated {
                        ContentUnavailableView("预览不可用", systemImage: "doc.badge.ellipsis")
                    } else {
                        ReadOnlyWebDocument(source: document.text, svg: format == .svg)
                    }
                }
            } else if failed {
                ContentUnavailableView("预览不可用", systemImage: "doc.badge.ellipsis")
            } else {
                ProgressView("正在准备预览…")
            }
        }
        .task {
            let worker = Task.detached(priority: .userInitiated) { [url, format] in
                try DocumentText(url: url, format: format)
            }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                document = result
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func markdown(_ text: String) -> some View {
        let blocks = ChatMessage.Block.splitFences(text)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(blocks.indices, id: \.self) { i in
                    if case let .code(_, source) = blocks[i] {
                        ScrollView(.horizontal) {
                            Text(verbatim: source).font(.body.monospaced()).textSelection(.enabled).padding(12)
                        }
                        .background(.quaternary, in: .rect(cornerRadius: 12))
                    } else {
                        MessageProse(source: blocks[i].markdown, term: "")
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(20)
        }
        .environment(\.openURL, OpenURLAction { _ in .discarded })
    }
}

private struct DocumentText: Sendable {
    let text: String
    let truncated: Bool

    init(url: URL, format: DocumentFormat) throws {
        try Task.checkCancellation()
        let limit = format == .html || format == .svg ? 2 * 1024 * 1024 : 256 * 1024
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        try Task.checkCancellation()
        truncated = data.count > limit
        let prefix = data.prefix(limit)
        let value: String?
        if prefix.starts(with: [0xff, 0xfe]) || prefix.starts(with: [0xfe, 0xff]) {
            value = String(data: prefix, encoding: .utf16)
        } else {
            // 文件可能刚好在多字节标量中间截断，最多舍弃尾部三个字节。
            let start = prefix.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
            let bytes = prefix.dropFirst(start)
            var decoded = String(data: bytes, encoding: .utf8)
            if truncated {
                for count in 1...3 where decoded == nil {
                    decoded = String(data: bytes.dropLast(count), encoding: .utf8)
                }
            }
            value = decoded
        }
        guard let value, !value.utf8.contains(0) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        text = value
    }
}

struct SelectableSource: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.dataDetectorTypes = []
        view.adjustsFontForContentSizeCategory = true
        let font = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
        view.textContainerInset = UIEdgeInsets(top: 16, left: 15, bottom: 16, right: 15)
        view.text = text
        view.isFindInteractionEnabled = true
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {}
}

private struct ReadOnlyWebDocument: View {
    let source: String
    let svg: Bool
    @State private var page: WebDocumentCover?
    @State private var failed = false

    var body: some View {
        Group {
            if let page {
                WebPage(page: page)
            } else if failed {
                ContentUnavailableView("预览不可用", systemImage: "doc.badge.ellipsis")
            } else {
                ProgressView("正在准备预览…")
            }
        }
        .task {
            do {
                let html = svg
                    ? #"<style>body{margin:0}img{width:100%;height:100dvh;object-fit:contain}</style><img src="data:image/svg+xml;base64,\#(Data(source.utf8).base64EncodedString())">"#
                    : source
                let result = try await WebDocumentCover.readOnly(html)
                try Task.checkCancellation()
                page = result
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private struct WebPage: UIViewRepresentable {
        let page: WebDocumentCover
        func makeUIView(context: Context) -> WKWebView { page.view }
        func updateUIView(_ view: WKWebView, context: Context) {}
        static func dismantleUIView(_ view: WKWebView, coordinator: ()) { view.stopLoading() }
    }
}
