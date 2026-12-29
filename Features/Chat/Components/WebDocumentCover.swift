import WebKit
import UIKit

/// 静态快照和主动交互使用相同的离线规则。交互页只在明确启动后创建。
@MainActor final class WebDocumentCover: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static var rendering = false
    private static var blocker: WKContentRuleList?
    private var finished = false
    let view: WKWebView

    private init(frame: CGRect, interactive: Bool, blocker: WKContentRuleList) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = interactive
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        config.userContentController.add(blocker)
        view = WKWebView(frame: frame, configuration: config)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
    }

    private static func make(_ source: String, frame: CGRect, interactive: Bool) async throws -> WebDocumentCover {
        if blocker == nil {
            let rules = #"[{"trigger":{"url-filter":"^(https?|wss?|ftp|file):"},"action":{"type":"block"}}]"#
            blocker = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "DockletLocalOnly", encodedContentRuleList: rules)
        }
        guard let blocker else { throw LinkError.invalid }
        try Task.checkCancellation()
        let page = WebDocumentCover(frame: frame, interactive: interactive, blocker: blocker)
        page.view.loadHTMLString(ReplyPreview.document(source, interactive: interactive), baseURL: nil)
        return page
    }

    static func readOnly(_ source: String) async throws -> WebDocumentCover {
        try await make(source, frame: .zero, interactive: false)
    }

    static func interactive(_ source: String) async throws -> WebDocumentCover {
        try await make(source, frame: .zero, interactive: true)
    }

    static func render(_ source: String, size: CGSize? = nil) async throws -> UIImage {
        while rendering { try await Task.sleep(for: .milliseconds(60)) }
        rendering = true
        defer { rendering = false }
        let frame = CGRect(origin: .zero, size: size ?? CGSize(width: 400, height: 208))
        let style = size == nil ? "<style>body{font:15px -apple-system;overflow:hidden}img,svg{max-width:100%;max-height:198px}</style>" : ""
        let page = try await make(style + source, frame: frame, interactive: false)
        defer { page.view.stopLoading() }
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(50))
            if page.finished {
                let options = WKSnapshotConfiguration()
                options.snapshotWidth = NSNumber(value: Double(min(1440, frame.width * 2)))
                return try await page.view.takeSnapshot(configuration: options)
            }
        }
        throw LinkError.timeout
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = navigationAction.targetFrame, !navigationAction.shouldPerformDownload,
              navigationAction.navigationType == .other else { return .cancel }
        let allowed = target.isMainFrame ? "about:blank" : "about:srcdoc"
        return navigationAction.request.url?.absoluteString == allowed ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? { nil }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}
