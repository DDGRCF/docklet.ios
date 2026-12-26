import Foundation
import BotMotion

@main struct AvatarContract {
    @MainActor static func main() throws {
        // Kotlin Random(seed) 合成样本，包含种子边界和近期习惯覆盖天性的情况。
        for (seed, label) in [(Int32.min, "energetic"), (-1, "curious"), (0, "social"),
                              (5, "energetic"), (6, "calm"), (Int32.max, "curious")] {
            precondition(AvatarGrowth(seed: seed).personality == label)
        }
        var growth = AvatarGrowth(seed: 6)
        for _ in 0..<30 { growth.experience(.bond) }
        let profile = AgentIdentity(tool: "pi", portrait: 2, name: "private", bio: "not shared", growth: growth)
        let member = AgentIdentity.decisionMember(tool: "pi", identity: profile, state: "working")
        precondition(member.agent == "pi" && member.character == CabinCatalog.name(2))
        precondition(member.personality == "social" && member.state == "working")
        precondition(AgentIdentity.decisionMember(tool: " Claude-Code ", identity: nil, state: "idle").agent == "claude")
        precondition(AgentIdentity.decisionMember(tool: "Antigravity", identity: nil, state: "idle").agent == "agy")
        let suite = "AvatarContract-" + UUID().uuidString
        guard let prefs = UserDefaults(suiteName: suite) else { fatalError("isolated preferences") }
        defer { prefs.removePersistentDomain(forName: suite) }
        let station = AgentIdentities(stationId: "node", defaults: prefs)
        let group = AgentIdentities(stationId: "node", defaults: prefs, groupMembers: true)
        let pending = AgentIdentities.key(tool: "pi", conversation: "", sid: "sid")
        let stable = AgentIdentities.key(tool: "pi", conversation: "final", sid: "sid")
        prefs.set(["node/old": ["avatar": 36, "name": "old"]], forKey: AgentIdentities.defaultsKey)
        let old = AgentIdentities.key(tool: "pi", conversation: "old", sid: "")
        station.promote(tool: "pi", conversation: "old", sid: "")
        precondition(station.getOrNull(old, tool: "pi")?.portrait == 18)
        precondition(station.getOrNull(AgentIdentities.key(tool: "codex", conversation: "old", sid: ""), tool: "codex") == nil)

        let person = AgentIdentity(tool: "pi", portrait: 29, name: "Bird")
        station.save(pending, person)
        station.trackStart(tool: "pi", sid: "sid", instance: "fresh")
        station.promote(tool: "pi", conversation: "final", sid: "sid", instance: "unrelated")
        precondition(station.getOrNull(stable, tool: "pi") == nil)
        station.learn(pending, tool: "pi", action: "search")
        station.promote(tool: "pi", conversation: "final", sid: "sid", instance: "fresh")
        precondition(station.getOrNull(pending, tool: "pi") == nil)
        let item = AgentIdentities.lookup(stationId: "node", convId: "final", sid: "sid", tool: "pi", defaults: prefs)
        precondition(item?.growth.tasks == 1 && item?.growth.seed == person.growth.seed)
        precondition(AgentIdentities.lookup(stationId: "other", convId: "final", sid: "sid", tool: "pi", defaults: prefs) == nil)

        group.save("room/pi", AgentIdentity(tool: "pi", portrait: 19))
        station.bindGroup(group, memberKey: "room/pi", tool: "pi", conversation: "final", sid: "sid", automatic: false)
        precondition(group.getOrNull("room/pi", tool: "pi") == nil)
        precondition(station.getOrNull(stable, tool: "pi") == item)

        group.save("room/pi", AgentIdentity(tool: "pi", portrait: 23))
        station.bindGroup(group, memberKey: "room/pi", tool: "pi", conversation: "auto", sid: "new", automatic: true)
        let automatic = AgentIdentities.key(tool: "pi", conversation: "auto", sid: "new")
        precondition(station.getOrNull(automatic, tool: "pi")?.portrait == 23)
        precondition(station.neighbors(except: stable).count == 2)
        station.clear(stable)
        precondition(station.getOrNull(stable, tool: "pi") == nil)
        print("avatar contract ok")
    }
}
