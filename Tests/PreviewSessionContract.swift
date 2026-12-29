import Foundation

private final class Original: Sendable {}
private typealias Session = PreviewSession<Original>

private enum ReadError: LocalizedError {
    case failed
    var errorDescription: String? { "read failed" }
}

/// 即使任务已取消也继续返回指定的进度、原件或错误，模拟无法中止的底层读取。
@MainActor private final class ControlledRead {
    enum Step { case progress(Int, Int), succeed, fail }
    private var reader: CheckedContinuation<Step, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private(set) var attempts = 0
    private(set) var cancelled = false
    private(set) weak var original: Original?

    func load(_ progress: Session.Progress) async throws -> Original {
        attempts += 1
        defer { signal() }
        while true {
            let step: Step = await withCheckedContinuation {
                precondition(reader == nil, "Duplicate read")
                reader = $0
                signal()
            }
            cancelled = Task.isCancelled
            switch step {
            case let .progress(done, total): progress(done, total)
            case .succeed:
                let result = Original()
                original = result
                return result
            case .fail: throw ReadError.failed
            }
        }
    }

    private func signal() {
        let pending = observer
        observer = nil
        pending?.resume()
    }

    /// 每一步都等到读取方处理完指令、请求下一步或退出后再继续。
    func send(_ step: Step) async {
        if reader == nil { await withCheckedContinuation { observer = $0 } }
        guard let pending = reader else { fatalError("Missing read") }
        reader = nil
        await withCheckedContinuation {
            observer = $0
            pending.resume(returning: step)
        }
    }
}

@main @MainActor private struct PreviewSessionContract {
    static func main() async {
        immediateContent()
        await replaceCancelledRead()
        await retryFailedRead()
        await expandInPlace()
        await separateWindows()
        print("Preview ownership, cancellation, retry and independent windows passed")
    }

    static func checkEmpty(_ session: Session) {
        precondition(session.id == nil && session.title.isEmpty && !session.closing)
        precondition(session.content == nil && session.fraction == nil && session.error == nil)
    }

    static func immediateContent() {
        let session = Session()
        let id = session.begin("first", content: Original())!
        weak var retained = session.content
        precondition(retained != nil && !session.close(UUID()))
        precondition(session.begin("duplicate", content: Original()) == nil)
        precondition(session.begin("duplicate") { _ in fatalError("Unexpected load") } == nil)
        precondition(session.close(id) && !session.close(id))
        precondition(session.closing && session.id == id && session.title == "first")
        precondition(retained != nil && session.content === retained)
        precondition(session.begin("too early", content: Original()) == nil)
        session.finish(id)
        checkEmpty(session)
        precondition(retained == nil)
    }

    static func replaceCancelledRead() async {
        let session = Session()
        let old = ControlledRead(), next = ControlledRead()
        let first = session.begin("first", load: old.load)!
        session.retry()
        await old.send(.progress(3, 8))
        precondition(old.attempts == 1 && session.fraction == 0.375)
        precondition(session.close(first))
        await old.send(.progress(8, 8))
        precondition(old.cancelled && session.fraction == 0.375)
        session.finish(first)
        let second = session.begin("second", load: next.load)!
        precondition(second != first && session.fraction == nil)
        await next.send(.progress(1, 2))
        session.finish(first)
        precondition(!session.close(first))
        await old.send(.progress(1, 8))
        await old.send(.succeed)
        precondition(session.id == second && session.title == "second" && session.fraction == 0.5)
        precondition(session.content == nil && old.original == nil && session.error == nil)
        session.retry()
        await next.send(.succeed)
        precondition(next.attempts == 1 && next.original != nil && session.content === next.original)
        session.close(second)
        precondition(next.original != nil)
        session.finish(second)
        precondition(next.original == nil)
        checkEmpty(session)
    }

    static func retryFailedRead() async {
        let session = Session(), read = ControlledRead()
        let id = session.begin("retry", load: read.load)!
        await read.send(.progress(5, 0))
        precondition(session.fraction == nil)
        await read.send(.progress(-1, 8))
        precondition(session.fraction == 0)
        await read.send(.progress(9, 8))
        precondition(session.fraction == 1)
        await read.send(.fail)
        precondition(session.error == "read failed" && session.content == nil)
        session.retry()
        precondition(session.error == nil && session.fraction == nil && session.id == id)
        await read.send(.progress(1, 4))
        precondition(read.attempts == 2 && session.fraction == 0.25)
        await read.send(.succeed)
        precondition(session.content != nil && session.content === read.original && session.error == nil)
        session.finish(id)
        checkEmpty(session)
    }

    static func expandInPlace() async {
        let session = Session(), full = ControlledRead()
        let id = session.begin("large.txt", content: Original())!
        weak var summary = session.content
        session.expand(UUID()) { _ in fatalError("过期的摘要不得启动完整下载") }
        precondition(summary != nil)
        session.expand(id, load: full.load)
        session.expand(id) { _ in fatalError("不能重复下载") }
        precondition(summary == nil && session.id == id && session.content == nil)
        await full.send(.progress(2, 8))
        precondition(session.fraction == 0.25 && session.title == "large.txt")
        await full.send(.succeed)
        precondition(session.content === full.original && full.original != nil)
        session.close(id)
        session.expand(id) { _ in fatalError("退场期间不能下载") }
        session.finish(id)
        precondition(full.original == nil)
        checkEmpty(session)
    }

    static func separateWindows() async {
        let left = Session(), right = Session()
        let first = ControlledRead(), second = ControlledRead()
        let a = left.begin("same", load: first.load)!
        let b = right.begin("same", load: second.load)!
        await first.send(.progress(1, 4))
        await second.send(.progress(3, 4))
        precondition(a != b && left.fraction == 0.25 && right.fraction == 0.75)
        left.finish(a)
        await first.send(.progress(4, 4))
        await first.send(.fail)
        checkEmpty(left)
        precondition(first.cancelled && right.id == b && right.fraction == 0.75 && right.error == nil)
        await second.send(.succeed)
        precondition(!second.cancelled && right.content != nil && right.content === second.original)
        right.finish(b)
        checkEmpty(right)
    }
}
