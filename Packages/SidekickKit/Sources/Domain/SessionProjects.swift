import Foundation

/// 工程以单台工作站为界，临时实例、正式对话与同名群使用不同的键。
struct SessionProjects: Codable, Equatable {
    struct Folder: Codable, Identifiable, Equatable {
        let id: String
        var name: String
        var members: Set<String>
        var collapsed = false
    }

    private(set) var folders: [Folder] = []
    private var seen: [String: Set<String>] = [:]
    private(set) var order: [String] = []

    static func key(tool: String, conversation: String, sid: String) -> String {
        let permanent = !conversation.isEmpty && !conversation.hasPrefix("_pending_")
        return "\(tool.utf8.count):\(tool):" + (permanent ? "c:" + conversation : "s:" + sid)
    }

    func owner(_ key: String) -> Folder? { folders.first { $0.members.contains(key) } }

    mutating func create(_ name: String, member: String) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !clean.isEmpty else { return }
        move(member, to: nil)
        folders.append(Folder(id: UUID().uuidString, name: clean, members: [member]))
    }

    mutating func rename(_ id: String, to name: String) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !clean.isEmpty, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = clean
    }

    mutating func remove(_ id: String) { folders.removeAll { $0.id == id } }

    mutating func toggle(_ id: String) {
        if let i = folders.firstIndex(where: { $0.id == id }) { folders[i].collapsed.toggle() }
    }

    mutating func move(_ key: String, to id: String?) {
        guard id == nil || folders.contains(where: { $0.id == id }) else { return }
        for i in folders.indices {
            if folders[i].id == id { folders[i].members.insert(key) }
            else { folders[i].members.remove(key) }
        }
    }

    mutating func reorder(_ keys: [String]) {
        let moved = Set(keys)
        guard moved.count == keys.count else { return }
        order = Array((keys + order.filter { !moved.contains($0) }).prefix(2048))
    }

    mutating func bind(_ entry: RemoteEntry) {
        guard !entry.sessionID.isEmpty else { return }
        let old = Self.key(tool: entry.tool, conversation: "", sid: entry.sessionID)
        let new = entry.projectKey
        guard old != new else { return }
        if let group = owner(old) {
            move(old, to: nil)
            if owner(new) == nil { move(new, to: group.id) }
        }
        if let i = order.firstIndex(of: old) {
            if order.contains(new) { order.remove(at: i) } else { order[i] = new }
        }
    }

    /// 只处理第一次确认的绑定，后续刷新不会撤销用户移出、删除或改名的决定。
    mutating func linkGroup(id: String, name: String, members: [(tool: String, conversation: String, sid: String)]) {
        guard !id.isEmpty else { return }
        var current = Set<String>(), fresh = Set<String>()
        for member in members where !member.sid.isEmpty && !member.tool.isEmpty &&
            !member.conversation.isEmpty && !member.conversation.hasPrefix("_pending_") {
            let key = Self.key(tool: member.tool, conversation: member.conversation, sid: member.sid)
            current.insert(key)
            guard seen[id]?.contains(key) != true, owner(key) == nil,
                  owner(Self.key(tool: member.tool, conversation: "", sid: member.sid)) == nil else { continue }
            fresh.insert(key)
        }
        seen[id] = current.isEmpty ? nil : current
        guard !fresh.isEmpty else { return }
        let group = "group:" + id
        if let i = folders.firstIndex(where: { $0.id == group }) {
            folders[i].members.formUnion(fresh)
        } else {
            folders.append(Folder(id: group, name: name, members: fresh))
        }
    }
}

extension RemoteEntry {
    var projectKey: String {
        SessionProjects.key(tool: tool, conversation: conversation, sid: sessionID)
    }
}
