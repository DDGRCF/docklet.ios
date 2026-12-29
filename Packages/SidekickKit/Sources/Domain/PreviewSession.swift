import Foundation
import Observation

/// 每个窗口只允许一项预览。关闭动画结束前仍持有原件，迟到的进度和结果只认自己的请求。
@Observable @MainActor final class PreviewSession<Content> {
    typealias Progress = @MainActor (Int, Int) -> Void
    typealias Loader = @MainActor (Progress) async throws -> Content

    private(set) var id: UUID?
    private(set) var title = ""
    private(set) var content: Content?
    private(set) var error: String?
    private(set) var fraction: Double?
    private(set) var closing = false
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var loader: Loader?

    func begin(_ title: String, content: Content) -> UUID? {
        guard id == nil else { return nil }
        self.title = title
        self.content = content
        id = UUID()
        return id
    }

    func begin(_ title: String, load: @escaping Loader) -> UUID? {
        guard id == nil else { return nil }
        self.title = title
        loader = load
        id = UUID()
        retry()
        return id
    }

    /// 大文件先显示摘要，用户确认后才在当前预览继续读取完整文件。
    func expand(_ id: UUID, load: @escaping Loader) {
        guard self.id == id, !closing, worker == nil, content != nil else { return }
        content = nil
        loader = load
        retry()
    }

    func retry() {
        guard let id, !closing, worker == nil, let loader else { return }
        fraction = nil
        error = nil
        worker = Task { [weak self] in
            defer { if self?.id == id { self?.worker = nil } }
            do {
                try Task.checkCancellation()
                let result = try await loader { completed, total in
                    guard let self, self.id == id, !self.closing, total > 0 else { return }
                    self.fraction = Double(min(total, max(0, completed))) / Double(total)
                }
                guard let self, self.id == id, !self.closing, !Task.isCancelled else { return }
                self.loader = nil
                self.content = result
            } catch {
                guard let self, self.id == id, !self.closing, !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    @discardableResult
    func close(_ id: UUID) -> Bool {
        guard self.id == id, !closing else { return false }
        closing = true
        worker?.cancel()
        loader = nil
        return true
    }

    func finish(_ id: UUID) {
        guard self.id == id else { return }
        close(id)
        worker = nil
        self.id = nil
        content = nil
        title = ""
        error = nil
        fraction = nil
        closing = false
    }
}
