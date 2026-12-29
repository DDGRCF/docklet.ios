import SwiftUI
import QuickLook

/// 每个文件只有一个查看器。导航、标题与关闭由所在窗口的预览容器提供。
struct DocumentPreview: View {
    let url: URL
    let mime: String

    var body: some View {
        if url.isFileURL {
            DocumentReader(url: url, format: DocumentFormat(name: url.lastPathComponent, mime: mime))
                .id(url)
        } else {
            ContentUnavailableView("预览不可用", systemImage: "doc.badge.ellipsis")
        }
    }
}

private struct DocumentReader: View {
    let url: URL
    let format: DocumentFormat
    @State private var sourceMode = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                DocumentActions(url: url, canShowSource: [.markdown, .html, .svg].contains(format),
                                sourceMode: $sourceMode)
            }
    }

    @ViewBuilder private var content: some View {
        switch format {
        case .zip, .sqlite:
            DataFilePreview(url: url, format: format)
        case .animated:
            AnimatedDocument(url: url)
        case .text, .markdown, .html, .svg:
            ReadableDocument(url: url, format: format, sourceMode: sourceMode)
        case .pdf, .image, .video, .audio, .system:
            if QLPreviewController.canPreview(url as NSURL) {
                SystemDocument(url: url)
            } else {
                ContentUnavailableView("预览不可用", systemImage: "doc.badge.ellipsis")
            }
        }
    }
}

/// 嵌入系统预览，禁止文档内链接跳转。外部应用必须通过底栏明确选择。
private struct SystemDocument: UIViewControllerRepresentable {
    let url: URL

    @MainActor final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let item: NSURL
        init(url: URL) { item = url as NSURL }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { item }
        func previewController(_ controller: QLPreviewController, shouldOpen url: URL, for item: any QLPreviewItem) -> Bool {
            false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

private struct DocumentActions: View {
    let url: URL
    let canShowSource: Bool
    @Binding var sourceMode: Bool
    @State private var presenter = FileActionController()
    @State private var noApplication = false

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                dock.fixedSize()
                HStack(spacing: 12) {
                    modeButton
                    fileButtons.labelStyle(.iconOnly)
                }.fixedSize()
                dock.labelStyle(.iconOnly).dynamicTypeSize(...DynamicTypeSize.xxxLarge).fixedSize()
            }
            // 锚点跟随末尾的“用其他应用打开”，切换布局时仍是同一个控制器。
            .background(alignment: .trailing) {
                FileActionAnchor(controller: presenter)
                    .frame(width: 44, height: 44)
                    .padding(.trailing, 6)
                    .allowsHitTesting(false)
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .alert("未找到可打开此文件的应用。", isPresented: $noApplication) {
            Button("关闭", role: .cancel) {}
        }
    }

    private var dock: some View {
        HStack(spacing: 12) {
            modeButton
            fileButtons
        }
    }

    @ViewBuilder private var modeButton: some View {
        if canShowSource {
            Button { sourceMode.toggle() } label: {
                Group {
                    if sourceMode {
                        Label("显示预览", systemImage: "eye")
                    } else {
                        Label("查看源码", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
                .padding(.horizontal, 14)
                .frame(minWidth: 48, minHeight: 48)
                .contentShape(.capsule)
            }
            .foregroundStyle(.tint)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityShowsLargeContentViewer()
        }
    }

    private var fileButtons: some View {
        HStack(spacing: 4) {
            ShareLink(item: url) {
                command("分享文件", icon: "square.and.arrow.up")
            }
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("sharePreviewFile")
            Button { presenter.save(url) } label: {
                command("另存文件", icon: "square.and.arrow.down")
            }
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("savePreviewFile")
            Button { noApplication = !presenter.open(url) } label: {
                command("用其他应用打开", icon: "arrow.up.forward.app")
            }
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("openPreviewFile")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .capsule)
    }

    private func command(_ title: LocalizedStringKey, icon: String) -> some View {
        Label(title, systemImage: icon)
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }
}

/// 从当前窗口的操作栏交接文件，不查找全局 key window，也不将大文件读入内存。
private struct FileActionAnchor: UIViewControllerRepresentable {
    let controller: FileActionController
    func makeUIViewController(context: Context) -> FileActionController {
        controller.view.backgroundColor = .clear
        return controller
    }
    func updateUIViewController(_ controller: FileActionController, context: Context) {}
}

private final class FileActionController: UIViewController, UIDocumentInteractionControllerDelegate {
    private var menu: UIDocumentInteractionController?

    private var canPresent: Bool {
        guard viewIfLoaded?.window != nil, !view.bounds.isEmpty, menu == nil else { return false }
        var host: UIViewController? = self
        while let current = host {
            if current.presentedViewController != nil || current.isBeingDismissed { return false }
            host = current.parent
        }
        return true
    }

    func save(_ url: URL) {
        guard canPresent else { return }
        present(UIDocumentPickerViewController(forExporting: [url], asCopy: true), animated: true)
    }

    func open(_ url: URL) -> Bool {
        guard canPresent else { return true }
        let controller = UIDocumentInteractionController(url: url)
        controller.delegate = self
        menu = controller
        guard controller.presentOpenInMenu(from: view.bounds, in: view, animated: true) else {
            menu = nil
            return false
        }
        return true
    }

    func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
        if menu === controller { menu = nil }
    }
}

private struct DataFilePreview: View {
    let url: URL
    let format: DocumentFormat
    @State private var archive: DataFileReader.Archive?
    @State private var database: DataFileReader.Page?
    @State private var table: String?
    @State private var page = 0
    @State private var failed = false
    @State private var busy = false
    @State private var search = ""

    private struct Request: Equatable, Sendable {
        let url: URL
        let format: DocumentFormat
        let table: String?
        let page: Int
    }

    private var requestID: Request { Request(url: url, format: format, table: table, page: page) }

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView("预览不可用", systemImage: "doc.badge.ellipsis")
            } else if let archive {
                if archive.entries.isEmpty {
                    ContentUnavailableView("压缩包为空", systemImage: "archivebox")
                } else {
                    archiveList(archive)
                }
            } else if let database {
                if database.tables.isEmpty {
                    ContentUnavailableView("没有可浏览的数据表", systemImage: "tablecells")
                } else {
                    databaseTable(database)
                }
            } else {
                ProgressView("正在准备预览…")
            }
        }
        .task(id: requestID) { await read() }
    }

    private func archiveList(_ archive: DataFileReader.Archive) -> some View {
        List {
            Section("压缩包目录") {
                ForEach(archive.entries.indices, id: \.self) { index in
                    let item = archive.entries[index]
                    if search.isEmpty || item.name.localizedCaseInsensitiveContains(search) {
                        HStack {
                            Label(item.name, systemImage: item.size < 0 ? "folder" : "doc")
                                .lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                            Spacer()
                            if item.size >= 0 {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))
                                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if archive.truncated { Text("已达到文件预览上限。").foregroundStyle(.secondary) }
            }
        }
        .searchable(text: $search, prompt: "搜索文件名")
    }

    private func databaseTable(_ database: DataFileReader.Page) -> some View {
        VStack(spacing: 12) {
            HStack {
                Picker("数据表", selection: Binding(get: { table ?? database.tables.first ?? "" }, set: {
                    page = 0
                    table = $0
                })) {
                    ForEach(database.tables, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                Spacer()
                if busy { ProgressView() }
                Button("上一页", systemImage: "chevron.left") { page -= 1 }.disabled(page == 0)
                Text((page + 1).formatted()).monospacedDigit()
                Button("下一页", systemImage: "chevron.right") { page += 1 }.disabled(!database.more)
            }
            .disabled(busy).labelStyle(.iconOnly).padding(.horizontal)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    Section {
                        ForEach(database.rows.indices, id: \.self) { i in
                            cells(database.rows[i])
                                .background(i.isMultiple(of: 2) ? Color.primary.opacity(0.04) : Color.clear)
                        }
                    } header: {
                        cells(database.columns).fontWeight(.semibold).background(.regularMaterial)
                    }
                }
            }
            .id(page)
        }
    }

    private func cells(_ values: [String]) -> some View {
        HStack(spacing: 0) {
            ForEach(values.indices, id: \.self) { i in
                Text(verbatim: values[i]).font(.footnote.monospaced()).textSelection(.enabled)
                    .lineLimit(4).frame(width: 160, alignment: .leading).padding(10)
            }
        }
    }

    private func read() async {
        busy = true
        defer { if !Task.isCancelled { busy = false } }
        let request = requestID
        let worker = Task.detached(priority: .userInitiated) { () throws -> (DataFileReader.Archive?, DataFileReader.Page?) in
            if request.format == .zip {
                return (try DataFileReader.archive(request.url), nil)
            }
            return (nil, try DataFileReader.database(request.url, table: request.table, page: request.page))
        }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            archive = result.0
            database = result.1
        } catch { if !Task.isCancelled { failed = true } }
    }
}
