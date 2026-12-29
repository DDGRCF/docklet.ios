import SwiftUI

/// 只读原件的所有权随预览走，消息行、草稿和缓存可独立释放。
struct PreviewDocument {
    let url: URL
    var mime = ""
    let owner: AnyObject
}

@Observable @MainActor final class PreviewRouter {
    fileprivate enum Item {
        case document(PreviewDocument)
        case view(AnyView)
        case workspace(WorkspaceDocument)
    }

    fileprivate let session = PreviewSession<Item>()
    @ObservationIgnored fileprivate weak var window: UIWindow?
    @ObservationIgnored private weak var controller: UIViewController?
    @ObservationIgnored var playingInline = 0
    fileprivate(set) var phase = ScenePhase.active
    var activeHTML: UUID?
    var isPresenting: Bool { session.id != nil }

    func show<Content: View>(_ title: String, @ViewBuilder content: () -> Content) {
        guard !isPresenting else { return }
        present(session.begin(title, content: .view(AnyView(content()))))
    }

    func open(_ file: PreviewFile) {
        let original = PreviewDocument(url: file.url, owner: file)
        present(session.begin(file.name, content: .document(original)))
    }

    func open(_ chat: RemoteChat, id: String, name: String, expected: Data, reload: Bool = false) {
        load(name) { progress in
            let file = try await chat.download(id, name: name, expected: expected, reload: reload, progress: progress)
            return PreviewDocument(url: file.url, mime: file.mime, owner: file)
        }
    }

    func workspace(_ chat: RemoteChat, path: String, attach: (() -> Void)? = nil) {
        let name = (path as NSString).lastPathComponent
        present(session.begin(name) { progress in
            let read = try await chat.readWorkspaceFile(path, full: false) { progress($0, $1) }
            return .workspace(WorkspaceDocument(chat: chat, path: path, read: read, attach: attach))
        })
    }

    func downloadFull(_ item: WorkspaceDocument, id: UUID) {
        session.expand(id) { progress in
            let read = try await item.chat.readWorkspaceFile(item.path, full: true) { progress($0, $1) }
            guard read.copy != nil else { throw LinkError.invalid }
            return .workspace(WorkspaceDocument(chat: item.chat, path: item.path, read: read, attach: item.attach))
        }
    }

    func load(_ title: String, operation: @escaping @MainActor (@MainActor (Int, Int) -> Void) async throws -> PreviewDocument) {
        present(session.begin(title) { progress in .document(try await operation(progress)) })
    }

    /// 只从触发操作的窗口呈现，覆盖当前检查器或面板时保留下层视图和工作站连接。
    private func present(_ id: UUID?) {
        guard let id, session.id == id, !session.closing else { return }
        guard let window, var presenter = window.rootViewController else { session.finish(id); return }
        while let child = presenter.presentedViewController { presenter = child }
        if let transition = presenter.transitionCoordinator, presenter.isBeingDismissed || presenter.isBeingPresented {
            let waiting = transition.animate(alongsideTransition: nil) { [weak self] _ in
                Task { @MainActor in self?.present(id) }
            }
            if waiting { return }
        }
        guard presenter.viewIfLoaded?.window === window, !presenter.isBeingDismissed,
              !(presenter is UIAlertController) else { session.finish(id); return }
        let page = PreviewPage(router: self, id: id)
        let host = PreviewController(rootView: page)
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .coverVertical
        host.isModalInPresentation = true
        controller = host
        presenter.present(host, animated: true)
        if host.presentingViewController == nil { session.finish(id) }
    }

    func dismiss(then action: (@MainActor () -> Void)? = nil) {
        guard let id = session.id, session.close(id) else { return }
        guard let controller, let presenter = controller.presentingViewController,
              presenter.presentedViewController === controller else { session.finish(id); return }
        // 分享或导出页可能还在最上层，退出账户时从原始呈现者收起整条链。
        presenter.dismiss(animated: true) { [session] in
            session.finish(id)
            action?()
        }
    }
}

private final class PreviewController: UIHostingController<PreviewPage> {
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil || presentingViewController?.isBeingDismissed == true {
            rootView.router.session.finish(rootView.id)
        }
    }
}

private struct PreviewPage: View {
    let router: PreviewRouter
    let id: UUID

    var body: some View {
        let session = router.session
        NavigationStack {
            Group {
                switch session.content {
                case .view(let view): view
                case .workspace(let item): WorkspacePreview(item: item, id: id)
                case .document(let file): DocumentPreview(url: file.url, mime: file.mime)
                case nil:
                    if let error = session.error {
                        ContentUnavailableView {
                            Label("预览不可用", systemImage: "doc.badge.ellipsis")
                        } description: {
                            Text(verbatim: error)
                        } actions: {
                            Button("重试", systemImage: "arrow.clockwise") { session.retry() }
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        VStack(spacing: 20) {
                            ProgressView(value: session.fraction) { Text("正在准备预览…") }
                                .frame(maxWidth: 320)
                            Button("取消下载") { router.dismiss() }
                        }.padding()
                    }
                }
            }
            .navigationTitle(Text(verbatim: session.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成", systemImage: "xmark") { router.dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("closePreview")
                }
            }
        }
        .environment(router)
        .environment(\.openURL, OpenURLAction { WorkspaceLink.external($0) ? .systemAction : .discarded })
        .tint(SidekickStyle.accent)
        .overlay { if router.phase != .active { SidekickStyle.paper.ignoresSafeArea() } }
    }
}

private struct PreviewWindowAnchor: UIViewRepresentable {
    let router: PreviewRouter
    final class Anchor: UIView {
        weak var router: PreviewRouter?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            // 主视图被工作站全屏覆盖时可能暂时离开视图层级。
            if let window { router?.window = window }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        anchor.router = router
        return anchor
    }

    func updateUIView(_ view: Anchor, context: Context) {}
}

/// State 归 WindowGroup 中的每个窗口所有。继承该环境的菜单、面板和消息都走同一个入口。
struct WindowPreviews: ViewModifier {
    @State private var router = PreviewRouter()
    @Environment(\.scenePhase) private var phase
    let account: AccountModel

    func body(content: Content) -> some View {
        content
            .environment(router)
            .background { PreviewWindowAnchor(router: router) }
            .onChange(of: phase, initial: true) { _, next in router.phase = next }
            .onChange(of: account.session?.tokens.device_id) { _, _ in
                router.activeHTML = nil
                router.dismiss()
            }
    }
}
