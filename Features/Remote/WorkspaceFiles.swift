import Foundation

enum WorkspaceLink {
    static func external(_ url: URL) -> Bool {
        ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "")
    }

    /// 只把当前工作区下的绝对路径和普通相对路径传给 Bridge。绝不在设备上解析文件。
    static func relative(_ url: URL, cwd: String) -> String? {
        guard cwd.hasPrefix("/"), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == nil || parts.scheme?.lowercased() == "file",
              parts.host?.isEmpty != false, parts.port == nil, parts.user == nil, parts.password == nil,
              parts.query == nil, var path = parts.percentEncodedPath.removingPercentEncoding,
              !url.relativeString.hasPrefix("//"), !path.hasPrefix("//"), !path.contains("\\"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if path.hasPrefix("/") {
            let root = cwd.hasSuffix("/") ? cwd : cwd + "/"
            guard path.hasPrefix(root) else { return nil }
            path.removeFirst(root.count)
        } else if parts.scheme != nil { return nil }
        if path.hasPrefix("./") { path.removeFirst(2) }
        return valid(path) ? path : nil
    }

    static func valid(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !path.hasPrefix("~") && !path.contains("\0") &&
            !components.contains("..") && !components.contains(".") && !components.contains("")
    }
}

struct WorkspaceRead {
    let copy: WorkspaceCopy?
    let text: Data
    let size: Int
    let binary: Bool
    static let downloadLimit = 512 * 1024 * 1024
    static let textLimit = 256 * 1024
}

private actor WorkspaceWriter {
    private let copy: WorkspaceCopy
    private var file: FileHandle?

    init(_ copy: WorkspaceCopy) { self.copy = copy }

    func append(_ bytes: Data, last: Bool) throws {
        try Task.checkCancellation()
        if file == nil {
            try FileManager.default.createDirectory(at: copy.url.deletingLastPathComponent(), withIntermediateDirectories: false)
            #if os(iOS)
            try Data().write(to: copy.url, options: [.withoutOverwriting, .completeFileProtection])
            #else
            try Data().write(to: copy.url, options: .withoutOverwriting)
            #endif
            file = try FileHandle(forWritingTo: copy.url)
        }
        guard let file else { throw LinkError.invalid }
        try file.write(contentsOf: bytes)
        if last { try file.close() }
    }

    static func cachedPrefix(_ copy: WorkspaceCopy) async throws -> Data? {
        guard let file = try? FileHandle(forReadingFrom: copy.url) else { return nil }
        defer { try? file.close() }
        guard try file.seekToEnd() == UInt64(copy.size) else { return nil }
        try file.seek(toOffset: 0)
        if copy.binary { return Data() }
        return try file.read(upToCount: WorkspaceRead.textLimit) ?? Data()
    }
}

extension RemoteChat {
    /// 首块由工作站确认缓存是否仍可用。后续块固定首块版本，完整关闭文件后才允许缓存和分享。
    func readWorkspaceFile(_ path: String, full: Bool, progress: (Int, Int) -> Void) async throws -> WorkspaceRead {
        let channel = link
        let epoch = generation
        let name = (path as NSString).lastPathComponent
        guard WorkspaceLink.valid(path) else { throw LinkError.invalid }
        let key = (entry.cwd + "\0" + path) as NSString
        let cache = mediaCache.workspace
        let previous = cache.object(forKey: key)
        let limit = full ? 1 << 30 : WorkspaceRead.textLimit
        @MainActor func check() throws {
            try Task.checkCancellation()
            guard connected && link === channel else { throw LinkError.offline }
            guard generation == epoch else { throw CancellationError() }
        }
        @MainActor func page(_ offset: Int, _ revision: String) async throws -> Fields {
            try check()
            let body: Fields = ["session_id": entry.sessionID, "cwd": entry.cwd, "rel_path": path,
                                "offset": String(offset), "limit": limit, "if_revision": revision]
            let result = try await channel.call("read_file", body, "read_file_resp")
            try check()
            return result
        }
        var part = try await page(0, previous?.revision ?? "")
        if part.flag("not_modified") {
            guard let previous, previous.revision == part.string("revision"),
                  previous.size == part.number("total_size"), part.string("data").isEmpty else { throw LinkError.invalid }
            if let prefix = try await WorkspaceWriter.cachedPrefix(previous) {
                try check()
                return WorkspaceRead(copy: previous, text: prefix, size: previous.size, binary: previous.binary)
            }
            cache.removeObject(forKey: key)
            part = try await page(0, "")
        }
        let version = part.string("revision")
        let size = part.number("total_size")
        let binary = part.flag("is_binary")
        guard !part.flag("not_modified"), !version.isEmpty, version.utf8.count <= 96, size >= 0 else {
            throw LinkError.invalid
        }
        guard !full || size <= WorkspaceRead.downloadLimit else { throw LinkError.limit }
        let copy = WorkspaceCopy(name: name, revision: version, size: size, binary: binary)
        let writer = WorkspaceWriter(copy)
        var prefix = Data()
        var offset = 0
        repeat {
            guard !part.flag("not_modified"), part.string("revision") == version,
                  part.number("total_size") == size, part.flag("is_binary") == binary else {
                throw LinkError.rejected(NSLocalizedString("文件已更改，请重新打开。", comment: ""))
            }
            guard let bytes = part.bytes("data"), bytes.count <= min(limit, 1024 * 1024),
                  !bytes.isEmpty || size == 0, offset + bytes.count == part.number("next_offset"),
                  offset + bytes.count <= size, part.flag("eof") == (offset + bytes.count == size) else {
                throw LinkError.invalid
            }
            if !binary && prefix.count < WorkspaceRead.textLimit {
                prefix.append(bytes.prefix(WorkspaceRead.textLimit - prefix.count))
            }
            if !full && size > 2 * 1024 * 1024 {
                return WorkspaceRead(copy: nil, text: prefix, size: size, binary: binary)
            }
            guard !part.flag("truncated") else { throw LinkError.limit }
            offset += bytes.count
            try await writer.append(bytes, last: offset == size)
            try check()
            progress(offset, size)
            if offset == size { break }
            part = try await page(offset, version)
        } while true
        cache.setObject(copy, forKey: key, cost: size)
        return WorkspaceRead(copy: copy, text: prefix, size: size, binary: binary)
    }
}
