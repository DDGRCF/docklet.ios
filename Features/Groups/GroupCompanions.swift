import SwiftUI

struct GroupEditorTarget: Identifiable {
    let id: String
}

extension AgentRoom {
    @MainActor func identity(_ store: AgentIdentities, _ tool: String) -> AgentIdentity {
        store.draftOrDefault(avatarKey(tool), tool: tool)
    }
}

struct GroupPortrait: View {
    let store: AgentIdentities
    let room: AgentRoom
    let tool: String
    let size: CGFloat

    var body: some View {
        let person = room.identity(store, tool)
        AgentAvatar(identity: person, size: size)
            .overlay(alignment: .bottomTrailing) {
                if size >= 32 {
                    AgentIcon(tool: tool, size: size >= 48 ? 16 : 12).padding(2)
                        .background(SidekickStyle.surface, in: Circle())
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: person.name))
    }
}
