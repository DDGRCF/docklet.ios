import Foundation
import CryptoKit
import MLX
import Metal

/// 全部窗口共享只读权重。无会话缓存，输入、临时状态、结果只在本次调用存在。
actor D3Engine {
    static let shared = D3Engine()
    static let key = "docklet.d3.dual.3269.enabled"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: key) }
    private static let directory = URL.applicationSupportDirectory.appending(path: "Docklet/D3", directoryHint: .isDirectory)
    private static let file = directory.appending(path: D3Archive.digest + ".litertlm")
    static var installed: Bool { FileManager.default.fileExists(atPath: file.path) }

    private struct Model {
        let tokenizer: D3Tokenizer
        let network: D3MLX
    }
    private var model: Model?

    private func verify(_ file: URL) throws -> D3Archive {
        let meta = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true,
              meta.fileSize == D3Archive.length else { throw D3Archive.Failure.invalid }
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        var sha = SHA256()
        for offset in stride(from: 0, to: data.count, by: 4 << 20) {
            try Task.checkCancellation()
            sha.update(data: data[offset..<min(data.count, offset + (4 << 20))])
        }
        guard sha.finalize().map({ String(format: "%02x", $0) }).joined() == D3Archive.digest else {
            throw D3Archive.Failure.invalid
        }
        return try D3Archive(verified: data)
    }

    func install(from file: URL?) async throws {
        if let file {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            try installCopy(file)
        } else {
            let (location, response) = try await URLSession.shared.download(from: D3Archive.source)
            defer { try? FileManager.default.removeItem(at: location) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try installCopy(location)
        }
    }

    private func installCopy(_ url: URL) throws {
        try Task.checkCancellation()
        let fs = FileManager.default
        var root = Self.directory
        try fs.createDirectory(at: root, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true,
              properties.fileSize == D3Archive.length else { throw D3Archive.Failure.invalid }
        let staging = root.appending(path: UUID().uuidString)
        defer { try? fs.removeItem(at: staging) }
        try fs.copyItem(at: url, to: staging)
        _ = try verify(staging)
        try Task.checkCancellation()
        if Self.installed { _ = try fs.replaceItemAt(Self.file, withItemAt: staging) }
        else { try fs.moveItem(at: staging, to: Self.file) }
        disable()
    }

    private func load() throws -> Model {
        try Task.checkCancellation()
        if let model { return model }
        guard MTLCreateSystemDefaultDevice() != nil else { throw D3Archive.Failure.unavailable }
        let source = try verify(Self.file)
        let tokenizer = try D3Tokenizer(data: source.tokenizer())
        try Task.checkCancellation()
        MLX.Memory.cacheLimit = 32 << 20
        let loaded = Model(tokenizer: tokenizer, network: D3MLX(source: source))
        model = loaded
        return loaded
    }

    func enable() throws {
        do {
            // 用静默、点头两条合成留出题确认双头能在本机完成计算，再启用真实会话。
            let loaded = try load()
            for (text, label) in [("我在发呆，你先别理我。", 0), ("好，就这么办。", 2)] {
                let sample = "<|im_start|>direct\nself=codex/cat/curious/idle\nuser/user=\"\(text)\"<|im_end|>"
                let output = try loaded.network.predict(loaded.tokenizer.encode(sample))
                guard output == (label, label) else { throw D3Archive.Failure.unavailable }
            }
            try Task.checkCancellation()
            UserDefaults.standard.set(true, forKey: Self.key)
        } catch {
            disable()
            throw error
        }
    }

    func fits(_ prompt: String) throws -> Bool {
        guard Self.isEnabled else { throw CancellationError() }
        return try load().tokenizer.fits(prompt)
    }

    func predict(_ prompt: String) throws -> (intent: Int, expression: Int)? {
        guard Self.isEnabled else { return nil }
        let loaded = try load()
        let ids = try loaded.tokenizer.encode(prompt)
        try Task.checkCancellation()
        return try loaded.network.predict(ids)
    }

    func unload() {
        guard model != nil else { return }
        model = nil
        MLX.Memory.clearCache()
    }

    func disable() {
        UserDefaults.standard.set(false, forKey: Self.key)
        unload()
    }

    func remove() throws {
        disable()
        if Self.installed { try FileManager.default.removeItem(at: Self.file) }
    }
}
