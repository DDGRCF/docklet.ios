import Foundation

/// 置顶与归档只保存当前格式的有序、无重复 JSON 字符串数组。
struct SessionIDs: RawRepresentable, Equatable {
    enum Key: String, CaseIterable {
        case demoPinned = "docklet.demo.pinnedIDs"
        case demoArchived = "docklet.demo.archivedIDs"
        case remotePinned = "docklet.remote.pinnedIDs"
        case remoteArchived = "docklet.remote.archivedIDs"
    }

    private var ids = Set<String>()

    init() {}

    init?(rawValue: String) {
        guard let values = try? JSONDecoder().decode([String].self, from: Data(rawValue.utf8)),
              values.allSatisfy(Self.valid) else { return nil }
        ids = Set(values)
        guard ids.count == values.count, self.rawValue == rawValue else { return nil }
    }

    var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(ids.sorted()) else { preconditionFailure("无法编码会话标识") }
        return String(decoding: data, as: UTF8.self)
    }

    private static func valid(_ id: String) -> Bool {
        !id.isEmpty && id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    mutating func toggle(_ id: String) {
        guard Self.valid(id) else { return }
        if ids.remove(id) == nil { ids.insert(id) }
    }
}
