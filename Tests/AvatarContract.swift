import Foundation
import BotMotion

@main struct AvatarContract {
    @MainActor static func main() throws {
        // Kotlin Random(seed) 合成样本，包含种子边界和近期习惯覆盖天性的情况。
        for (seed, label) in [(Int32.min, "energetic"), (-1, "curious"), (0, "social"),
                              (5, "energetic"), (6, "calm"), (Int32.max, "curious")] {
            precondition(AvatarGrowth(seed: seed).personality == label)
        }
        let suite = "AvatarContract-" + UUID().uuidString
        guard let prefs = UserDefaults(suiteName: suite) else { fatalError("isolated preferences") }
        defer { prefs.removePersistentDomain(forName: suite) }
        let station = AgentIdentities(stationId: "node", defaults: prefs)
        let group = AgentIdentities(stationId: "node", defaults: prefs, groupMembers: true)
        let pending = AgentIdentities.key(tool: "pi", conversation: "", sid: "sid")
        let stable = AgentIdentities.key(tool: "pi", conversation: "final", sid: "sid")
        let sprite = AgentIdentities.key(tool: "pi", conversation: "sprite", sid: "")
        station.save(sprite, AgentIdentity(tool: "pi", portrait: 36))
        precondition(station.getOrNull(sprite, tool: "pi")?.portrait == 36)
        precondition(station.getOrNull(AgentIdentities.key(tool: "codex", conversation: "sprite", sid: ""), tool: "codex") == nil)

        let person = AgentIdentity(tool: "pi", portrait: 29, name: "Bird")
        station.save(pending, person)
        station.trackStart(tool: "pi", sid: "sid", instance: "fresh")
        station.promote(tool: "pi", conversation: "final", sid: "sid", instance: "unrelated")
        precondition(station.getOrNull(stable, tool: "pi") == nil)
        station.learn(pending, tool: "pi", action: "search")
        station.promote(tool: "pi", conversation: "final", sid: "sid", instance: "fresh")
        precondition(station.getOrNull(pending, tool: "pi") == nil)
        let reader = AgentIdentities(stationId: "node", defaults: prefs)
        let item = reader.getOrNull(stable, tool: "pi")
        precondition(item?.growth.tasks == 1 && item?.growth.seed == person.growth.seed)
        precondition(AgentIdentities(stationId: "other", defaults: prefs).getOrNull(stable, tool: "pi") == nil)
        precondition(reader.getOrNull(stable, tool: "codex") == nil)

        group.save("room/pi", AgentIdentity(tool: "pi", portrait: 19))
        station.bindGroup(group, memberKey: "room/pi", tool: "pi", conversation: "final", sid: "sid", automatic: false)
        precondition(group.getOrNull("room/pi", tool: "pi") == nil)
        precondition(station.getOrNull(stable, tool: "pi") == item)

        group.save("room/pi", AgentIdentity(tool: "pi", portrait: 53))
        station.bindGroup(group, memberKey: "room/pi", tool: "pi", conversation: "auto", sid: "new", automatic: true)
        let automatic = AgentIdentities.key(tool: "pi", conversation: "auto", sid: "new")
        precondition(station.getOrNull(automatic, tool: "pi")?.portrait == 53)
        precondition(station.neighbors(except: stable).count == 2)
        let key = "4:node:" + stable
        guard var rows = prefs.dictionary(forKey: AgentIdentities.defaultsKey) as? [String: [String: Any]],
              let valid = rows[key] else { fatalError("缺少头像记录") }
        for field in ["tool", "born", "avatar", "growth", "name", "bio", "friends"] {
            rows[key] = valid
            rows[key]?.removeValue(forKey: field)
            prefs.set(rows, forKey: AgentIdentities.defaultsKey)
            precondition(reader.getOrNull(stable, tool: "pi") == nil)
        }
        rows[key] = valid
        rows[key]?["growth"] = "1:23:100:500:400:100"
        prefs.set(rows, forKey: AgentIdentities.defaultsKey)
        precondition(reader.getOrNull(stable, tool: "pi") == nil)
        station.clear(stable)
        precondition(station.getOrNull(stable, tool: "pi") == nil)
        print("avatar contract ok")
    }
}
