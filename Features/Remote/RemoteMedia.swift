import Foundation
import Observation
import CryptoKit
import UniformTypeIdentifiers

enum MediaDestination {
    case session(String)
    case group(String)
}

/// 每次预览独占一份原件。文件的生命周期跟随展示或分享它的路由。
final class PreviewDownload: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let mime: String

    fileprivate init(data: Data, filename: String, mime: String) async throws {
        try Task.checkCancellation()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(filename, isDirectory: false)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file, options: .atomic)
            #endif
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        self.url = file
        self.mime = mime
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

extension MediaCache {
    static func downloadName(_ name: String, mime: String) throws -> String {
        var filename = (name as NSString).lastPathComponent
        guard !["", ".", "..", "/"].contains(filename), !filename.contains("\0") else { throw LinkError.invalid }
        if (filename as NSString).pathExtension.isEmpty,
           let suffix = UTType(mimeType: mime)?.preferredFilenameExtension {
            filename += "." + suffix
        }
        return filename
    }

    static func upload(_ bytes: Data, name: String, to destination: MediaDestination, channel: any ChatChannel,
                       check: () throws -> Void, progress: (Int, Bool) -> Void) async throws -> (String, Data) {
        guard !bytes.isEmpty, bytes.count <= PreviewFile.uploadLimit else { throw LinkError.limit }
        try check()
        let target: (String, String)
        switch destination {
        case .session(let id): target = ("session_id", id)
        case .group(let id): target = ("group_id", id)
        }
        guard !target.1.isEmpty else { throw LinkError.invalid }
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
        let kind = type.conforms(to: .image) ? 1 : type.conforms(to: .movie) ? 2 : type.conforms(to: .audio) ? 3 : 0
        let uploadID = UUID().uuidString
        let digest = Data(SHA256.hash(data: bytes))
        var offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            try check()
            let end = min(offset + 1024 * 1024, bytes.count)
            let last = end == bytes.count
            var body: Fields = [target.0: target.1, "upload_id": uploadID, "filename": name,
                "mime_type": type.preferredMIMEType ?? "application/octet-stream", "kind": kind,
                "total_size": String(bytes.count), "data": bytes[offset..<end].base64EncodedString(),
                "offset": String(offset), "eof": last]
            if last { body["sha256_plain"] = digest.base64EncodedString() }
            progress(offset, last)
            let reply = try await channel.call("upload_media", body, "upload_media_resp")
            try check()
            progress(end, last)
            guard reply.string("upload_id") == uploadID, reply.number("next_offset") == end,
                  reply.flag("committed") == last else { throw LinkError.invalid }
            offset = end
            if last {
                guard reply.bytes("sha256_plain") == digest else { throw LinkError.invalid }
                let relative = reply.string("rel_path")
                if case .group = destination {
                    let key = reply.string("media_id")
                    guard relative.isEmpty, key.hasPrefix("agf-") else { throw LinkError.invalid }
                    return (key, digest)
                }
                guard relative.hasPrefix(".docklet/attachments/"),
                      !relative.split(separator: "/").contains(".."),
                      !relative.contains(where: { $0.isNewline }) else { throw LinkError.invalid }
                return (relative, digest)
            }
        }
        throw LinkError.invalid
    }

    func read(_ id: String, expected: Data, limit: Int, channel: any ChatChannel, reload: Bool = false,
              check: () throws -> Void = {}, progress: (Int, Int) -> Void = { _, _ in }) async throws -> MediaPayload {
        guard !id.isEmpty, limit > 0 else { throw LinkError.invalid }
        while reading.contains(id) || reading.count >= 3 {
            try check()
            try await Task.sleep(for: .milliseconds(60))
        }
        try Task.checkCancellation()
        try check()
        if !reload, let cached = payloads.object(forKey: id as NSString), cached.data.count <= limit,
           expected.isEmpty || cached.hash == expected {
            progress(cached.data.count, cached.data.count)
            return cached
        }
        if !reload, let cached = downloads?.lookup(id, hash: expected, limit: limit) {
            progress(cached.data.count, cached.data.count)
            return cached
        }
        reading.insert(id)
        defer { reading.remove(id) }
        var bytes = Data()
        var hash = expected
        var total = 0
        var mime = ""
        while true {
            try Task.checkCancellation()
            try check()
            let length = min(1024 * 1024, limit - bytes.count)
            guard length > 0 else { throw LinkError.invalid }
            let reply = try await channel.call("get_media",
                ["media_id": id, "offset": String(bytes.count), "limit": length], "media")
            try Task.checkCancellation()
            try check()
            if bytes.isEmpty {
                mime = reply.string("mime_type")
                total = reply.number("total_size")
                if hash.isEmpty { hash = reply.bytes("sha256_plain") ?? Data() }
            }
            guard total <= limit else { throw LinkError.limit }
            guard total > 0, reply.string("media_id") == id, total == reply.number("total_size"),
                  let chunk = reply.bytes("data"), !chunk.isEmpty, chunk.count <= length,
                  bytes.count + chunk.count <= total,
                  reply.number("next_offset") == bytes.count + chunk.count else { throw LinkError.invalid }
            bytes.append(chunk)
            progress(bytes.count, total)
            if reply.flag("eof") { break }
        }
        try Task.checkCancellation()
        try check()
        guard bytes.count == total, await Self.digest(bytes) == hash else { throw LinkError.invalid }
        try Task.checkCancellation()
        try check()
        let original = MediaPayload(bytes, hash: hash, mime: mime)
        downloads?.store(original, id: id)
        if bytes.count <= 6 * 1024 * 1024 { payloads.setObject(original, forKey: id as NSString, cost: bytes.count) }
        return original
    }

    private nonisolated static func digest(_ data: Data) async -> Data {
        Data(SHA256.hash(data: data))
    }
}

extension RemoteChat {
    func transfer(_ bytes: Data, name: String) async throws {
        guard canWrite else { throw LinkError.limit }
        let channel = link
        progress?.total = bytes.count
        let (relative, digest) = try await MediaCache.upload(bytes, name: name, to: .session(entry.sessionID), channel: channel) {
            guard canWrite, link === channel else { throw LinkError.offline }
            try checkTransfer()
        } progress: { completed, committing in
            progress?.committing = committing
            progress?.completed = completed
        }
        recordTransfer(relative, hash: digest)
        addFile(relative)
    }

    func readMedia(_ id: String, expected: Data, limit: Int, reload: Bool = false) async throws -> MediaPayload {
        let channel = link
        let epoch = generation
        return try await mediaCache.read(id, expected: expected, limit: limit, channel: channel, reload: reload) {
            guard connected && link === channel else { throw LinkError.offline }
            guard generation == epoch else { throw CancellationError() }
        }
    }

    func download(_ id: String, name: String, expected: Data, reload: Bool = false,
                  progress: @MainActor (_ completed: Int, _ total: Int) -> Void = { _, _ in }) async throws -> PreviewDownload {
        let channel = link
        let epoch = generation
        let wasClosed = closed
        @MainActor func check() throws {
            try Task.checkCancellation()
            guard connected, link === channel, generation == epoch, closed == wasClosed else { throw CancellationError() }
        }
        do {
            try check()
            let original = try await mediaCache.read(id, expected: expected, limit: 48 * 1024 * 1024,
                                                     channel: channel, reload: reload, check: { try check() }) { progress($0, $1) }
            try check()
            let filename = try MediaCache.downloadName(name, mime: original.mime)
            let file = try await PreviewDownload(data: original.data, filename: filename, mime: original.mime)
            try check()
            let count = original.data.count
            if let save = saveDownload {
                do {
                    try save(DownloadItem(id: id, name: filename, hash: original.hash, size: count, downloadedAt: Date()))
                } catch { self.error = String(format: NSLocalizedString("下载成功，未能保存记录。%@", comment: ""), error.localizedDescription) }
            } else {
                recordTransfer(FileTransfer(name: filename, uploading: false, total: count, completed: count,
                                            reference: id, hash: original.hash))
            }
            try check()
            return file
        } catch {
            try check()
            throw error
        }
    }
}

@MainActor @Observable
final class DownloadBatch {
    private(set) var current = ""
    private(set) var completed: [DownloadItem] = []
    private(set) var failed: [DownloadItem] = []
    private(set) var issue: String?
    private(set) var cancelled = false
    private(set) var total = 0

    func run(_ items: [DownloadItem], chat: RemoteChat, folder: URL) async {
        guard current.isEmpty else { return }
        completed = []
        failed = []
        issue = nil
        cancelled = false
        total = items.count
        let channel = chat.link
        #if os(iOS)
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        #endif
        defer { current = "" }
        for item in items {
            guard !Task.isCancelled, chat.connected, chat.link === channel else { cancelled = true; break }
            current = item.name
            do {
                let limit = 48 * 1024 * 1024
                guard item.size <= limit else { throw LinkError.limit }
                let payload = try await chat.readMedia(item.id, expected: item.hash, limit: limit)
                try Task.checkCancellation()
                let name = try MediaCache.downloadName(item.name, mime: payload.mime)
                let saved = try await Self.write(payload.data, name: name, folder: folder)
                let record = DownloadItem(id: item.id, name: saved, hash: payload.hash,
                                          size: payload.data.count, downloadedAt: Date())
                completed.append(record)
                do { try chat.saveDownload?(record) }
                catch { issue = String(format: NSLocalizedString("文件已保存，下载记录写入失败。%@", comment: ""), error.localizedDescription) }
            } catch {
                if Task.isCancelled || !chat.connected || chat.link !== channel { cancelled = true; break }
                failed.append(item)
                issue = item.name + " · " + error.localizedDescription
            }
        }
    }

    private nonisolated static func write(_ bytes: Data, name: String, folder: URL) async throws -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        for index in 1...1000 {
            try Task.checkCancellation()
            let candidate = index == 1 ? name : base + " (\(index))" + (ext.isEmpty ? "" : "." + ext)
            do {
                try bytes.write(to: folder.appendingPathComponent(candidate), options: .withoutOverwriting)
                return candidate
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
