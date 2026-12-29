import UIKit
import BotMotion

/// 每个头像控制器独占一份前台窗口。离开页面后，迟到的确认和推理结果都不能重新打开它。
@MainActor final class D3Dialogue {
    private var pending: Task<Void, Never>?
    private var result: (reaction: D3Scene.Reaction, start: Double)?
    private var member: D3Scene.Member?
    private var history: [D3Scene.Turn] = []
    private var baseline: Int?
    private var epoch = UUID()

    static var enabled: Bool {
        D3Engine.isEnabled && UIApplication.shared.applicationState == .active &&
            !UIAccessibility.isReduceMotionEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    var frame: (reaction: D3Scene.Reaction, step: Int)? {
        guard let result, Self.enabled else { return nil }
        let progress = (ProcessInfo.processInfo.systemUptime - result.start) / result.reaction.duration
        guard (0..<1).contains(progress) else { return nil }
        return (result.reaction, Int(progress * 16))
    }

    func interrupt() {
        pending?.cancel()
        pending = nil
        result = nil
    }

    func clear() {
        interrupt()
        epoch = UUID()
        baseline = nil
        history.removeAll()
        member = nil
    }

    func submit(_ scene: D3Scene) {
        interrupt()
        guard Self.enabled else { return }
        pending = Task { [weak self] in
            do {
                guard let input = try await scene.prompt(fits: { try await D3Engine.shared.fits($0) }),
                      !Task.isCancelled, Self.enabled,
                      let output = try await D3Engine.shared.predict(input),
                      !Task.isCancelled, Self.enabled,
                      let reaction = scene.reaction(intent: output.intent, expression: output.expression) else { return }
                self?.result = (reaction, ProcessInfo.processInfo.systemUptime)
            } catch {
                // 未下载、停用、超出窗口或取消时保持日常状态。正文与推理输入均不记日志。
            }
        }
    }

    /// 发送时只捕获用户实际键入的正文。引用、会话标识和附件均不拼进题面。
    func onReceipt(text: String, after sequence: Int) -> (@MainActor () -> Void)? {
        interrupt()
        guard Self.enabled, member != nil, D3Scene.allows(text) else { clear(); return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return { [weak self, epoch] in
            guard let self, epoch == self.epoch, Self.enabled, let member = self.member else { return }
            self.baseline = sequence
            self.append(.init(role: "user", agent: "user", text: value), member: member)
        }
    }

    func observe(messages: [ChatMessage], phase: String, identity: AgentIdentity, tool: String) {
        guard Self.enabled, ["idle", "thinking", "working"].contains(phase) else { clear(); return }
        let current = D3Scene.Member(tool: tool, portrait: identity.portrait, growth: identity.growth, working: phase != "idle")
        if member?.agent != current.agent || member?.character != current.character { clear() }
        member = current
        guard let baseline, phase == "idle", let sent = history.last, sent.role == "user",
              let reply = messages.last, reply.role == .assistant, case let .text(text)? = reply.blocks.last,
              let user = messages.last(where: { $0.role == .user }),
              let seq = Int(user.id.prefix { $0.isNumber }), seq > baseline else { return }
        // 群聊托管、后到的历史和其他终端发出的提问不能进入单聊窗口。
        let prose = user.blocks.compactMap { block -> String? in
            if case let .text(body) = block { return body.trimmingCharacters(in: .whitespacesAndNewlines) }
            return nil
        }
        guard !prose.contains(where: { GroupTaskPrompt(text: $0) != nil }),
              prose.contains(where: { $0.hasSuffix(sent.text) }) else { return }
        self.baseline = nil
        guard D3Scene.allows(text) else { clear(); return }
        append(.init(role: "assistant", agent: current.agent, text: text), member: current)
    }

    private func append(_ turn: D3Scene.Turn, member: D3Scene.Member) {
        history = Array(history.suffix(7)) + [turn]
        submit(D3Scene(member: member, peers: [], turns: history))
    }
}
