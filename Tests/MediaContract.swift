import Foundation

@MainActor private final class MediaChannel: ChatChannel {
    var listeners: [String: (Fields) -> Void] = [:]
    var chunks = 0
    var reads = 0
    var reject = true
    var sent: String?
    var saved = Data()
    var digest = ""
    var totalSize: Int?
    var onRead: (@MainActor () async throws -> Void)?

    func call(_ kind: String, _ body: Fields, _ response: String) async throws -> Fields {
        switch kind {
        case "subscribe", "get_session_config": return [:]
        case "upload_media":
            guard !reject else { throw LinkError.rejected("不支持该文件") }
            precondition(body.number("offset") == saved.count)
            saved.append(body.bytes("data")!)
            chunks += 1
            digest = body.string("sha256_plain")
            if body.string("group_id") == "group-test-1" {
                precondition(body["session_id"] == nil)
                return ["upload_id": body.string("upload_id"), "next_offset": String(saved.count),
                        "committed": body.flag("eof"), "media_id": "agf-synthetic", "sha256_plain": digest]
            }
            return ["upload_id": body.string("upload_id"), "next_offset": String(saved.count),
                    "committed": body.flag("eof"), "rel_path": ".docklet/attachments/test.png",
                    "sha256_plain": digest]
        case "get_media":
            reads += 1
            let callback = onRead
            onRead = nil
            try await callback?()
            let offset = body.number("offset")
            let end = min(saved.count, offset + body.number("limit"))
            return ["media_id": body.string("media_id"), "mime_type": "image/png", "total_size": String(totalSize ?? saved.count),
                    "data": saved[offset..<end].base64EncodedString(), "next_offset": String(end),
                    "eof": end == saved.count, "sha256_plain": digest]
        case "input": sent = body.string("text"); return [:]
        default: fatalError(kind)
        }
    }
}

@main struct MediaContract {
    @MainActor static func main() async throws {
        try await workspaceFileContract()
        let channel = MediaChannel()
        let downloads = VerifiedDownloads()
        let chat = RemoteChat(entry: RemoteEntry(["id": "s", "tool": "test", "backend": 3]), link: channel,
                              downloads: downloads)
        await chat.load(channel)
        chat.draft = "看这张图"
        let data = Data(repeating: 42, count: 1024 * 1024 + 1)
        let group = MediaChannel()
        group.reject = false
        let (key, hash) = try await MediaCache.upload(data, name: "test.png", to: .group("group-test-1"),
                                                      channel: group, check: {}, progress: { _, _ in })
        precondition(key == "agf-synthetic" && group.chunks == 2 && chat.draft == "看这张图")
        let shared = try await MediaCache().read(key, expected: hash, limit: PreviewFile.uploadLimit, channel: group)
        precondition(shared.data == data && group.reads == 2)
        chat.progress = FileTransfer(name: "test.png", uploading: true)
        do {
            try await chat.transfer(data, name: "test.png")
            fatalError("Rejected upload succeeded")
        } catch LinkError.rejected(_) {}
        chat.cancelTransfer()
        do {
            try await chat.transfer(data, name: "test.png")
            fatalError("Cancelled upload succeeded")
        } catch is CancellationError {}
        precondition(chat.draft == "看这张图" && chat.transfers.isEmpty && channel.sent == nil)
        channel.reject = false
        chat.progress = FileTransfer(name: "test.png", uploading: true)
        try await chat.transfer(data, name: "test.png")
        chat.progress = nil
        precondition(channel.chunks == 2 && channel.saved == data && channel.sent == nil)
        precondition(chat.draft == "看这张图" && chat.message.files == [".docklet/attachments/test.png"])
        let original = "看这张图\n@.docklet/attachments/test.png "
        chat.send()
        while chat.busy { await Task.yield() }
        precondition(channel.sent == original && chat.draft.isEmpty)
        var records: [DownloadItem] = []
        chat.saveDownload = { records.append($0) }
        do {
            _ = try await chat.download("m", name: "test.png", expected: Data([0]))
            fatalError("Mismatched hash accepted")
        } catch LinkError.invalid {}
        channel.totalSize = 48 * 1024 * 1024 + 1
        do {
            _ = try await chat.download("m", name: "test.png", expected: Data())
            fatalError("Oversized download accepted")
        } catch LinkError.limit {}
        channel.totalSize = nil
        do {
            _ = try await chat.readMedia("m", expected: Data(), limit: 512 * 1024)
            fatalError("Automatic preview exceeded budget")
        } catch LinkError.limit {}
        precondition(records.isEmpty)
        let inline = try await chat.readMedia("m", expected: Data(), limit: 6 * 1024 * 1024)
        precondition(inline.data == data && chat.error == nil && !chat.busy && chat.progress == nil)
        let before = channel.reads
        var updates: [Int] = []
        var first: PreviewDownload? = try await chat.download("m", name: "test", expected: Data()) { done, total in
            precondition(total == data.count)
            updates.append(done)
        }
        let url = first!.url
        precondition(channel.reads == before && updates == [data.count] && first?.mime == "image/png")
        let received = try Data(contentsOf: url)
        precondition(url.lastPathComponent == "test.png" && received == data)
        precondition(records.count == 1 && records[0].size == data.count && records[0].name == "test.png")
        let other = MediaCache(downloads: downloads)
        let copy = try await other.read("m", expected: inline.hash, limit: data.count, channel: channel)
        precondition(copy.data == data && channel.reads == before)
        precondition(downloads.lookup("m", hash: Data(), limit: data.count) == nil)
        precondition(downloads.lookup("m", hash: Data([0]), limit: data.count) == nil)
        precondition(downloads.lookup("m", hash: inline.hash, limit: data.count - 1) == nil)
        precondition(downloads.lookup("another", hash: inline.hash, limit: data.count) == nil)
        precondition(VerifiedDownloads().lookup("m", hash: inline.hash, limit: data.count) == nil)
        downloads.clear()
        precondition(downloads.lookup("m", hash: inline.hash, limit: data.count) == nil)
        updates.removeAll()
        let second = try await chat.download("m", name: "../test.png", expected: records[0].hash, reload: true) { done, total in
            precondition(total == data.count && !chat.busy && chat.progress == nil)
            updates.append(done)
        }
        precondition(channel.reads == before + 2 && records.count == 2 && updates == [1024 * 1024, data.count])
        precondition(first?.url != second.url && FileManager.default.fileExists(atPath: url.path))
        first = nil
        precondition(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        precondition(FileManager.default.fileExists(atPath: second.url.path))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("test.png")
        try Data([7]).write(to: existing)
        let batch = DownloadBatch()
        let item = DownloadItem(id: "m", name: "../test.png", hash: inline.hash, size: data.count)
        let large = DownloadItem(id: "large", name: "large.zip", hash: Data(), size: 49 * 1024 * 1024)
        await batch.run([large, item], chat: chat, folder: folder)
        precondition(batch.failed == [large] && batch.completed.count == 1 && records.count == 3)
        let preserved = try Data(contentsOf: existing)
        let exported = try Data(contentsOf: folder.appendingPathComponent("test (2).png"))
        precondition(preserved == Data([7]) && exported == data)
        precondition(DownloadItem.pending([large, item], query: "PNG", history: records).isEmpty)
        precondition(DownloadItem.pending([large, item], query: "zip", history: records) == [large])
        let changed = DownloadItem(id: "m", name: "test.png", hash: Data([1]), size: 1)
        precondition(DownloadItem.pending([changed], query: "", history: records) == [changed])
        let task = Task { await batch.run([item], chat: chat, folder: folder) }
        task.cancel()
        await task.value
        precondition(batch.cancelled && batch.completed.isEmpty && records.count == 3)
        let cancelled = Task {
            try await chat.download("cancelled", name: "test", expected: inline.hash) { done, total in
                if done == total { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await cancelled.value; fatalError("Cancelled preview accepted") } catch is CancellationError {}
        precondition(downloads.lookup("cancelled", hash: inline.hash, limit: data.count) == nil)
        channel.onRead = {
            chat.disconnect()
            await chat.load(channel)
        }
        do {
            _ = try await chat.download("stale", name: "test", expected: inline.hash) { _, _ in fatalError("Late progress") }
            fatalError("Late reply accepted")
        } catch is CancellationError {}
        channel.onRead = {
            channel.dispatch(["session_id": "s", "event_seq": "1", "reset": true])
            throw LinkError.timeout
        }
        do {
            _ = try await chat.download("reset", name: "test", expected: inline.hash)
            fatalError("Late failure accepted")
        } catch is CancellationError {}
        precondition(records.count == 3 && chat.error == nil)
        let upload = FileTransfer(name: "upload.jpg", uploading: true, total: 2048, completed: 10)
        chat.progress = upload
        chat.saveDownload = nil
        let independent = try await chat.download("m", name: "test", expected: inline.hash)
        precondition(chat.progress?.id == upload.id && chat.progress?.completed == 10 && !chat.busy)
        precondition(chat.transfers.first?.uploading == false && chat.transfers.first?.reference == "m")
        precondition(chat.transfers.first?.total == data.count && chat.transfers.first?.hash == inline.hash)
        chat.disconnect()
        precondition(FileManager.default.fileExists(atPath: independent.url.path))
        precondition(FileManager.default.fileExists(atPath: second.url.path))
        print("Batch download filtering, cancellation, partial failure and collision passed")
        print("Media rejection, cancellation, chunked upload, explicit send and checked preview passed")
    }
}
