import SwiftUI
import BotMotion

struct GroupEditorTarget: Identifiable {
    let id: String
}

extension GroupSession {
    var avatarKey: String { AgentIdentities.key(tool: tool, conversation: conversation, sid: id) }

    var status: String {
        switch state {
        case "approval": NSLocalizedString("等待审批", comment: "")
        case "input": NSLocalizedString("等待回答", comment: "")
        case "working": NSLocalizedString("正在处理", comment: "")
        default: NSLocalizedString("空闲", comment: "")
        }
    }

    var phase: String {
        switch state {
        case "approval", "working": state
        case "input": "question"
        default: "idle"
        }
    }
}

/// 临时形象属于群。绑定后的读写始终使用工作会话自己的资料。
@MainActor struct GroupFaces {
    let station: AgentIdentities
    let group: AgentIdentities

    struct Owner {
        let store: AgentIdentities
        let key: String
    }

    func owner(room: String, profile: GroupProfile) -> Owner {
        if profile.bound {
            let key = AgentIdentities.key(tool: profile.tool, conversation: profile.conversation, sid: profile.sessionID)
            return Owner(store: station, key: key)
        }
        return Owner(store: group, key: "\(room)/\(profile.tool)")
    }

    func owner(_ room: AgentRoom, _ tool: String) -> Owner {
        owner(room: room.id, profile: room.profiles[tool] ?? GroupProfile(tool))
    }

    func identity(_ room: AgentRoom, _ tool: String) -> AgentIdentity? {
        let source = owner(room, tool)
        return source.store.getOrNull(source.key, tool: tool)
    }

    func name(_ room: AgentRoom, _ tool: String) -> String {
        if let name = room.profiles[tool]?.name, !name.isEmpty { return name }
        if let name = identity(room, tool)?.name, !name.isEmpty, name != tool { return name }
        return tool.capitalized
    }

    func names(_ room: AgentRoom) -> [String: String] {
        room.members.reduce(into: [:]) { $0[$1] = name(room, $1) }
    }

    func sync(_ room: AgentRoom, space: GroupHost) {
        let bound = room.profiles.values.filter(\.bound)
        for member in bound {
            station.bindGroup(group, memberKey: room.avatarKey(member.tool), tool: member.tool,
                              conversation: member.conversation, sid: member.sessionID, automatic: member.automatic)
        }
        if !bound.isEmpty {
            space.linkGroup(room.id, room.name, bound.map { (tool: $0.tool, conversation: $0.conversation, sid: $0.sessionID) })
        }
    }
}

struct GroupPortrait: View {
    let faces: GroupFaces
    let room: AgentRoom
    let tool: String
    let size: CGFloat
    var phase: String = "still"
    var controller: AgentAvatarController? = nil

    var body: some View {
        AgentIconOrAvatar(tool: tool, identity: faces.identity(room, tool), iconSize: size * 0.8,
                          avatarSize: size, phase: phase, controller: controller, badge: true)
            .frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: faces.name(room, tool)))
    }
}

/// 每位成员只看自己收到的公开问题和回复。离场即销毁，普通会话和群聊不共享模型上下文。
@MainActor final class GroupReactions {
    private var controllers: [String: AgentAvatarController] = [:]
    private var window = GroupDecisionWindow()
    private var visible = false
    private(set) var epoch = UUID()

    func controller(_ tool: String) -> AgentAvatarController? {
        if let controller = controllers[tool] { return controller }
        let controller = AgentAvatarController()
        controllers[tool] = controller
        return controller
    }

    func setVisible(_ value: Bool) {
        visible = value
        if !value { clear() }
    }

    func clear() {
        epoch = UUID()
        window = GroupDecisionWindow()
        for controller in controllers.values { controller.dialogue.clear() }
    }

    private var enabled: Bool {
        visible && !UIAccessibility.isReduceMotionEnabled
    }

    func sent(previous: AgentRoom, current: AgentRoom, command: Fields, faces: GroupFaces, sessions: [GroupSession]) {
        guard enabled else { clear(); return }
        for controller in controllers.values { controller.dialogue.interrupt() }
        let configured = Set(current.members.filter { faces.identity(current, $0) != nil })
        guard window.accept(previous: previous, current: current, request: command.string("request_id"),
                            open: command.flag("allow_listeners"), configured: configured) else { return }
        for (tool, controller) in controllers {
            if window.listeners.contains(tool) { controller.onSend() }
        }
        guard D3Dialogue.enabled else { clear(); return }
        observe(current, faces: faces, sessions: sessions)
    }

    func observe(_ room: AgentRoom, faces: GroupFaces, sessions: [GroupSession]) {
        guard enabled, D3Dialogue.enabled else { return }
        let active = Set(room.typing)
        let profiles = room.profiles
        var configured: Set<String> = []
        var blocked: Set<String> = []
        let members = room.members.map { tool -> D3Scene.Member in
            let identity = faces.identity(room, tool)
            if identity != nil { configured.insert(tool) }
            if let profile = profiles[tool], sessions.first(where: profile.matches)?.awaitingUser == true {
                blocked.insert(tool)
            }
            return D3Scene.Member(tool: tool, portrait: identity?.portrait, growth: identity?.growth,
                                  working: active.contains(tool))
        }
        let updates = window.observe(room, configured: configured)
        for (tool, controller) in controllers where window.discarded || !window.listeners.contains(tool) || blocked.contains(tool) {
            controller.dialogue.clear()
        }
        for member in members {
            let tool = member.agent
            guard !blocked.contains(tool), let rows = updates[tool], let last = rows.last,
                  let controller = controller(tool) else { continue }
            if last.role == "assistant" { controller.onStreamChunk(chars: last.text.count) }
            let turns = rows.map { D3Scene.Turn(role: $0.role, agent: $0.agent, text: $0.text, audience: $0.audience) }
            controller.dialogue.submit(D3Scene(member: member, peers: members.filter { $0.agent != tool }, turns: turns))
        }
    }
}
