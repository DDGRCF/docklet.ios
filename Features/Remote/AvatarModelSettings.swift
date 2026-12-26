import SwiftUI
import UniformTypeIdentifiers
import BotMotion

/// 系统下载任务可在切换页面和锁屏时继续。只有用户手动下载时才连接模型仓库。
private final class AvatarDownload: NSObject, URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > AvatarEngineHost.bytes { downloadTask.cancel(); return }
        if totalBytesWritten / 1_048_576 != (totalBytesWritten - bytesWritten) / 1_048_576 {
            Task { @MainActor in AvatarInstallation.shared.received = totalBytesWritten }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        do {
            guard let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, [200, 206].contains(status)
            else { throw URLError(.badServerResponse) }
            try FileManager.default.moveItem(at: location, to: copy)
            Task { @MainActor in AvatarInstallation.shared.install(copy, imported: false) }
        } catch {
            Task { @MainActor in AvatarInstallation.shared.downloadFailed() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in AvatarInstallation.shared.downloadFailed(resume: data) }
    }
}

@MainActor @Observable
final class AvatarInstallation {
    static let shared = AvatarInstallation()
    private static let source = "https://huggingface.co/DDGRCF/Docklet-d1-2B-Daily-GGUF/resolve/de43a915b4f02fc517722088140d4056e0cf5b7b/Docklet-d1-2B-Daily.gguf"
    private let session: URLSession
    private let pauseFile = URL.cachesDirectory.appending(path: "avatar-d1-daily.resume")
    private let host = AvatarEngineHost.shared
    private var work: Task<Void, Never>?
    private var downloadTask: URLSessionDownloadTask?
    private var pausing = false
    var downloading: Bool { downloadTask != nil }
    var busy = false
    var received: Int64 = 0
    var paused = false
    var installed = false
    var failed = false
    var benchmark: Int?
    var enabled = false {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "avatar-model-enabled")
            if !enabled { unload() }
        }
    }

    private init() {
        let config = URLSessionConfiguration.background(withIdentifier: "io.github.ddgrcf.docklet.d1-daily")
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpMaximumConnectionsPerHost = 1
        session = URLSession(configuration: config, delegate: AvatarDownload(), delegateQueue: nil)
        enabled = AvatarEngineHost.available && UserDefaults.standard.bool(forKey: "avatar-model-enabled")
        paused = FileManager.default.fileExists(atPath: pauseFile.path)
        busy = true
        Task {
            let tasks = await session.allTasks
            if let task = tasks.first as? URLSessionDownloadTask {
                downloadTask = task
                received = task.countOfBytesReceived
            }
            installed = await host.installed()
            if !installed { enabled = false }
            if work == nil { busy = false }
        }
    }

    func download() {
        guard !busy, !downloading, let source = URL(string: Self.source) else { return }
        received = 0
        failed = false
        pausing = false
        if let resume = try? Data(contentsOf: pauseFile) {
            downloadTask = session.downloadTask(withResumeData: resume)
            try? FileManager.default.removeItem(at: pauseFile)
        } else {
            downloadTask = session.downloadTask(with: source)
        }
        paused = false
        downloadTask?.resume()
    }

    func cancel() {
        if let task = downloadTask {
            pausing = true
            task.cancel(byProducingResumeData: { data in
                Task { @MainActor in
                    if let data { AvatarInstallation.shared.saveResume(data) }
                }
            })
        } else { work?.cancel() }
    }

    private func saveResume(_ data: Data) {
        do {
            try data.write(to: pauseFile, options: .atomic)
            paused = true
        } catch { failed = true }
    }

    func downloadFailed(resume: Data? = nil) {
        if let resume { saveResume(resume) }
        failed = !pausing
        pausing = false
        downloadTask = nil
    }

    func install(_ url: URL, imported: Bool) {
        downloadTask = nil
        busy = true
        failed = false
        work = Task {
            defer { if !imported { try? FileManager.default.removeItem(at: url) } }
            do {
                try await host.install(url, imported: imported)
                paused = false
                try? FileManager.default.removeItem(at: pauseFile)
                installed = true
            } catch { failed = !Task.isCancelled }
            work = nil
            busy = false
        }
    }

    func remove() {
        enabled = false
        busy = true
        work = Task {
            do {
                try await host.remove()
                try? FileManager.default.removeItem(at: pauseFile)
                paused = false
                installed = false
                failed = false
                benchmark = nil
            } catch { failed = true }
            busy = false
            work = nil
        }
    }

    func unload() { Task { await host.unload() } }

    func measure() {
        busy = true
        failed = false
        work = Task {
            do {
                try await host.load()
                let start = ProcessInfo.processInfo.systemUptime
                _ = try await host.evaluate([AvatarTurn(user: true, text: "最后一个测试通过了。")])
                benchmark = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            } catch { failed = !Task.isCancelled }
            busy = false
            work = nil
        }
    }
}

struct AvatarModelSettings: View {
    @State private var model = AvatarInstallation.shared
    @State private var importing = false
    @State private var confirming = false

    var body: some View {
        Form {
            Section {
                Text(verbatim: "Docklet-d1-2B-Daily · 1.18 GB").font(.headline)
                Text("avatar.model_details").font(.footnote).foregroundStyle(.secondary)
                if !AvatarEngineHost.available {
                    Text("avatar.engine_unavailable").foregroundStyle(.secondary)
                } else if model.downloading {
                    ProgressView(value: Double(model.received), total: Double(AvatarEngineHost.bytes))
                    Button("avatar.pause") { model.cancel() }
                } else if model.busy {
                    ProgressView()
                    Button("avatar.cancel") { model.cancel() }
                } else if model.installed {
                    Toggle("avatar.enable", isOn: $model.enabled)
                    Button("avatar.measure") { model.measure() }
                    if let elapsed = model.benchmark { Text(verbatim: "\(elapsed) ms") }
                    Button("avatar.unload") { model.unload() }
                } else {
                    Button(model.paused ? LocalizedStringKey("avatar.resume") : LocalizedStringKey("avatar.download")) {
                        model.download()
                    }
                    Button("avatar.import") { importing = true }
                }
                if model.failed { Text("avatar.model_error").foregroundStyle(.red) }
            } footer: {
                Text("avatar.model_privacy")
            }
            if (model.installed || model.paused) && !model.downloading && !model.busy {
                Button("avatar.delete", role: .destructive) { confirming = true }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            if case let .success(url) = result { model.install(url, imported: true) }
            else { model.failed = true }
        }
        .confirmationDialog("avatar.delete", isPresented: $confirming) {
            Button("avatar.delete", role: .destructive) { model.remove() }
        }
        .navigationTitle("avatar.model")
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.unload()
        }
    }
}
