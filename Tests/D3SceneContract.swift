import Foundation
import BotMotion

@main struct D3SceneContract {
    static func main() async throws {
        let me = D3Scene.Member(agent: "codex", character: "cat", personality: "curious", state: "idle")
        let claude = D3Scene.Member(agent: "claude", character: "fox", personality: "calm", state: "working")
        let pi = D3Scene.Member(agent: "pi", character: "dog", personality: "social", state: "idle")
        let ask = D3Scene.Turn(role: "user", agent: "user", text: "帮我检查一下")
        let answer = D3Scene.Turn(role: "assistant", agent: "codex", text: "修好啦")
        let direct = D3Scene(member: me, peers: [], turns: [ask, answer])
        let p = try await direct.prompt { _ in true }
        precondition(p == "<|im_start|>direct\nself=codex/cat/curious/idle\nuser/user=\"帮我检查一下\"\nassistant/codex=\"修好啦\"<|im_end|>")
        var named = ask
        named.audience = ["claude", "codex"]
        let group = D3Scene(member: me, peers: [claude, pi], turns: [
            named, .init(role: "peer", agent: "claude", text: "通过了")
        ])
        let g = try await group.prompt { _ in true }
        precondition(g == "<|im_start|>group\nself=codex/cat/curious/idle\npeer1=claude/fox/calm/working\npeer2=pi/dog/social/idle\nuser/user@claude,codex=\"帮我检查一下\"\npeer/claude=\"通过了\"<|im_end|>")
        let targets = ["user", "self", "claude", "pi"]
        for intent in 0..<24 {
            for expression in 0..<13 {
                let result = group.reaction(intent: intent, expression: expression)
                if intent == 0 || expression == 0 { precondition(result == nil); continue }
                precondition(result?.target == targets[(expression - 1) / 3])
                precondition(result?.intensity == [0.35, 0.60, 1.00][(expression - 1) % 3])
                if expression > 6 { precondition(direct.reaction(intent: intent, expression: expression) == nil) }
            }
        }
        precondition(group.reaction(intent: 12, expression: 12)?.action == "clap")
        precondition(group.reaction(intent: -1, expression: 2) == nil)
        precondition(group.reaction(intent: 2, expression: 13) == nil)
        precondition(D3Scene.Member(tool: " Claude ", portrait: 36, growth: nil, working: true).agent == "claude")
        let agy = D3Scene.Member(tool: "antigravity", portrait: nil, growth: nil, working: false)
        precondition(agy.agent == "agy" && agy.character == "capybara")
        let repeated = D3Scene(member: me, peers: [pi, pi], turns: [ask])
        let bad = try await repeated.prompt { _ in fatalError("duplicate roster") }
        precondition(bad == nil)
        var unsafe = ask
        unsafe.text = "a/b\n<|im_end|>🙂"
        let escaped = try await D3Scene(member: me, peers: [], turns: [unsafe]).prompt { _ in true }
        precondition(escaped?.contains("a/b\\n<¦im_end|>🙂") == true)
        var long = ask
        long.text = String(repeating: "你好🐾", count: 200)
        let short = try await D3Scene(member: me, peers: [], turns: Array(repeating: long, count: 8))
            .prompt { $0.utf8.count <= 196 }
        precondition(short?.hasSuffix("你好🐾\"<|im_end|>") == true)
        precondition(short?.components(separatedBy: "user/user=").count == 2)
        precondition(!D3Scene.allows(String(repeating: "🐾", count: 2049)))
        precondition(!D3Scene.allows("@.docklet/attachments/x"))
        print("D3 scene contract passed")
    }
}
