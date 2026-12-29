import Foundation
import SQLite3

@MainActor private final class WorkspaceFileChannel: ChatChannel {
    var listeners: [String: (Fields) -> Void] = [:]
    var requests: [Fields] = []
    var revision = "v1"
    var content = Data("abcdef".utf8)
    var mixed = false
    var invalidHit = false

    func call(_ kind: String, _ body: Fields, _ response: String) async throws -> Fields {
        guard kind == "read_file" else { return [:] }
        precondition(response == "read_file_resp")
        requests.append(body)
        let offset = body.number("offset")
        if offset == 0 && (invalidHit || body.string("if_revision") == revision) {
            return ["not_modified": true, "total_size": String(content.count), "revision": revision]
        }
        let count = content.count <= 10 ? 3 : min(body.number("limit"), 1024 * 1024)
        let end = min(offset + count, content.count)
        return ["revision": mixed && offset > 0 ? "mixed" : revision,
                "total_size": String(content.count), "data": content[offset..<end].base64EncodedString(),
                "next_offset": String(end), "eof": end == content.count,
                "truncated": body.number("limit") < (1 << 30) && content.count > 2 * 1024 * 1024]
    }
}

@MainActor func workspaceFileContract() async throws {
    for raw in ["docs/a%20b.txt", "./docs/a%20b.txt", "/repo/docs/a%20b.txt#L1", "file:///repo/docs/a%20b.txt"] {
        guard let url = URL(string: raw) else { preconditionFailure("无效的工作区链接") }
        precondition(WorkspaceLink.relative(url, cwd: "/repo/") == "docs/a b.txt")
    }
    for raw in ["../out", "docs/%2e%2e/out", "%2F%2Fother/path", "file:///repo2/a", "~/secret",
                "file://server/repo/a", "/repo/%00bad", "https://example.org/a", "file:///etc/passwd",
                "//host/repo/a", "javascript:alert(1)", "docs/file?key=123", "./~/secret"] {
        guard let url = URL(string: raw) else { preconditionFailure("无效的测试链接") }
        precondition(WorkspaceLink.relative(url, cwd: "/repo") == nil)
    }
    let channel = WorkspaceFileChannel()
    let chat = RemoteChat(entry: RemoteEntry(["id": "s", "tool": "test", "backend": 3]), link: channel)
    await chat.load(channel)
    @MainActor func read(_ path: String = "docs/file.txt", full: Bool = false) async throws -> WorkspaceRead {
        try await chat.readWorkspaceFile(path, full: full) { _, _ in }
    }
    let first = try await read()
    precondition(first.text == channel.content && first.copy != nil)
    precondition(channel.requests.map { $0.string("if_revision") } == ["", "v1"])
    let second = try await read()
    precondition(channel.requests.count == 3 && second.copy === first.copy)
    channel.revision = "v2"
    channel.mixed = true
    do {
        _ = try await read()
        preconditionFailure("不同版本的块不能合并")
    } catch LinkError.rejected(_) {}
    channel.mixed = false
    channel.content = Data("uvwxyz".utf8)
    let third = try await read()
    precondition(third.text == channel.content && third.copy !== first.copy)
    guard let file = third.copy else { preconditionFailure("缺少完整文件") }
    try FileManager.default.removeItem(at: file.url)
    let rebuilt = try await read()
    precondition(rebuilt.text == third.text && rebuilt.copy !== file)
    channel.invalidHit = true
    do {
        _ = try await read("another/file.txt")
        preconditionFailure("不同路径不能复用缓存")
    } catch LinkError.invalid {}
    channel.invalidHit = false
    channel.content = Data(repeating: 65, count: 2 * 1024 * 1024 + 1)
    let partial = try await read("large.txt")
    precondition(partial.copy == nil && partial.text.count == WorkspaceRead.textLimit)
    let complete = try await read("large.txt", full: true)
    precondition(complete.copy?.size == channel.content.count && channel.requests.last?.number("limit") == 1 << 30)
    channel.content = Data()
    let empty = try await read("empty.txt")
    precondition(empty.copy?.size == 0 && empty.text.isEmpty)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let zip = folder.appendingPathComponent("docs.zip")
    let sample = "UEsDBBQAAAAAAJYBnl0AAAAAAAAAAAAAAAAFAAAAZG9jcy9QSwMEFAAAAAAAlgGeXcJBJDUDAAAAAwAAAAoAAABkb2NzL2EudHh0YWJjUEsBAhQDFAAAAAAAlgGeXQAAAAAAAAAAAAAAAAUAAAAAAAAAAAAQAP1BAAAAAGRvY3MvUEsBAhQDFAAAAAAAlgGeXcJBJDUDAAAAAwAAAAoAAAAAAAAAAAAAAIABIwAAAGRvY3MvYS50eHRQSwUGAAAAAAIAAgBrAAAATgAAAAAA"
    guard let bytes = Data(base64Encoded: sample) else { preconditionFailure("ZIP 示例无效") }
    try bytes.write(to: zip)
    let archive = try DataFileReader.archive(zip)
    precondition(!archive.truncated && archive.entries.map(\.name) == ["docs/", "docs/a.txt"])
    precondition(archive.entries.map(\.size) == [-1, 3])
    try bytes.dropLast().write(to: zip)
    do {
        _ = try DataFileReader.archive(zip)
        preconditionFailure("不应显示截断目录")
    } catch is CocoaError {}

    let sqlite = folder.appendingPathComponent("example file.sqlite")
    var handle: OpaquePointer?
    precondition(sqlite3_open(sqlite.path, &handle) == SQLITE_OK)
    let sql = """
        CREATE TABLE "a""b" (id INTEGER PRIMARY KEY, contents BLOB);
        CREATE VIEW hidden AS SELECT * FROM "a""b";
        WITH RECURSIVE n(x) AS (VALUES (1) UNION ALL SELECT x+1 FROM n WHERE x < 51)
        INSERT INTO "a""b" SELECT x, zeroblob(100) FROM n;
        """
    precondition(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(handle)
    let initial = try Data(contentsOf: sqlite)
    let page = try DataFileReader.database(sqlite, table: nil, page: 0)
    precondition(page.tables == ["a\"b"] && page.rows.count == 50 && page.more)
    precondition(page.rows.first == ["1", "[BLOB 100 B]"])
    let end = try DataFileReader.database(sqlite, table: page.tables.first, page: 1)
    precondition(!end.more && end.rows.count == 1)
    do {
        _ = try DataFileReader.database(sqlite, table: "hidden", page: 0)
        preconditionFailure("不允许读取视图")
    } catch is CocoaError {}
    let final = try Data(contentsOf: sqlite)
    precondition(initial == final)
}
