import Foundation
import SQLite3

enum DataFileReader {
    struct Archive: Sendable {
        struct Entry: Sendable {
            let name: String
            let size: Int
        }
        let entries: [Entry]
        let truncated: Bool
    }

    struct Page: Sendable {
        let tables: [String]
        let columns: [String]
        let rows: [[String]]
        let more: Bool
    }

    /// 只读 ZIP 中央目录。条目名称仅显示，不解析成文件系统路径，也不解压。
    static func archive(_ url: URL) throws -> Archive {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size >= 22 else { throw CocoaError(.fileReadCorruptFile) }
        let start = size - min(size, 65535 + 22)
        try file.seek(toOffset: start)
        let tail = try file.readToEnd() ?? Data()
        guard tail.count >= 22 else { throw CocoaError(.fileReadCorruptFile) }
        func u16(_ data: Data, _ i: Int) -> Int { Int(data[i]) | (Int(data[i + 1]) << 8) }
        func u32(_ data: Data, _ i: Int) -> Int { u16(data, i) | (u16(data, i + 2) << 16) }
        guard let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            u32(tail, $0) == 0x06054b50 && $0 + 22 + u16(tail, $0 + 20) == tail.count
        }), u32(tail, end + 4) == 0 else { throw CocoaError(.fileReadCorruptFile) }
        let total = u16(tail, end + 10)
        var offset = u32(tail, end + 16)
        let bound = offset + u32(tail, end + 12)
        guard total != 0xffff, u16(tail, end + 8) == total, UInt64(bound) <= start + UInt64(end) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var entries: [Archive.Entry] = []
        for _ in 0..<min(total, 2000) {
            try Task.checkCancellation()
            try file.seek(toOffset: UInt64(offset))
            guard offset + 46 <= bound, let header = try file.read(upToCount: 46),
                  header.count == 46, u32(header, 0) == 0x02014b50 else { throw CocoaError(.fileReadCorruptFile) }
            let length = u16(header, 28)
            offset += 46 + length + u16(header, 30) + u16(header, 32)
            guard offset <= bound, length > 0, length <= 4096,
                  let bytes = try file.read(upToCount: length), bytes.count == length,
                  u32(header, 24) != 0xffffffff else { throw CocoaError(.fileReadCorruptFile) }
            let name = String(decoding: bytes, as: UTF8.self)
            entries.append(Archive.Entry(name: String(name.prefix(512)), size: name.hasSuffix("/") ? -1 : u32(header, 24)))
        }
        return Archive(entries: entries, truncated: total > entries.count)
    }

    /// 每次只打开私有只读副本。只接受普通表，列名和表名均由数据库元数据决定。
    static func database(_ url: URL, table: String?, page: Int) throws -> Page {
        guard url.isFileURL, (0...1_000_000).contains(page) else { throw CocoaError(.fileReadCorruptFile) }
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.absoluteString + "?immutable=1", &connection, flags, nil) == SQLITE_OK,
              let db = connection else {
            sqlite3_close(connection)
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_close(db) }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024)
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
        func rows(_ sql: String) throws -> [[String]] {
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let statement = query else {
                throw CocoaError(.fileReadCorruptFile)
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_stmt_readonly(statement) != 0 else { throw CocoaError(.fileReadCorruptFile) }
            var result: [[String]] = []
            while true {
                try Task.checkCancellation()
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return result }
                guard status == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
                result.append((0..<sqlite3_column_count(statement)).map { column in
                    guard let text = sqlite3_column_text(statement, column) else { return "NULL" }
                    return String(cString: text)
                })
            }
        }
        func quote(_ name: String) -> String {
            "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let tables = try rows("""
            SELECT name FROM sqlite_schema WHERE type='table' AND name NOT GLOB 'sqlite_*'
            AND sql LIKE 'CREATE TABLE %' AND length(name) <= 256 ORDER BY name LIMIT 256
            """).compactMap(\.first)
        guard let selected = table ?? tables.first else { return Page(tables: [], columns: [], rows: [], more: false) }
        guard tables.contains(selected) else { throw CocoaError(.fileReadCorruptFile) }
        let name = quote(selected)
        let columns = try rows("SELECT name FROM pragma_table_info('\(selected.replacingOccurrences(of: "'", with: "''"))') WHERE length(name) <= 256 LIMIT 64").compactMap(\.first)
        guard !columns.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let fields = columns.map { column in
            let id = quote(column)
            return "CASE typeof(\(id)) WHEN 'blob' THEN '[BLOB ' || length(\(id)) || ' B]' WHEN 'text' THEN substr(\(id),1,256) ELSE \(id) END"
        }.joined(separator: ",")
        let values = try rows("SELECT \(fields) FROM \(name) LIMIT 51 OFFSET \(page * 50)")
        return Page(tables: tables, columns: columns, rows: Array(values.prefix(50)), more: values.count > 50)
    }
}
