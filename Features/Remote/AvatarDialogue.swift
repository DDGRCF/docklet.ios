import SwiftUI
import BotMotion
import CryptoKit
#if canImport(AvatarDecision)
import AvatarDecision
#endif

/// 仅处理本页的发送和相应的公开文字。离场、锁屏和关闭时清空，不保存或记录对话。
@MainActor
final class AvatarDialogue {
    private var pending: Task<Void, Never>?
    private var userText: String?
    private var baseline: String?
    private var turns: [AvatarTurn] = []
    private var deadline = 0.0
    private var clip: String?
    private var gaze = (x: 0.0, y: 0.0)
    private var member: AvatarDecisionMember?

    var lookX: Double { action == nil ? 0 : gaze.x }
    var lookY: Double { action == nil ? 0 : gaze.y }

    func setMember(_ value: AvatarDecisionMember?) {
        if member?.agent != value?.agent || member?.character != value?.character {
            clear()
        }
        member = value
    }

    var action: String? {
        guard ProcessInfo.processInfo.systemUptime < deadline, AvatarInstallation.shared.enabled else { return nil }
        return clip
    }

    func interrupt() {
        pending?.cancel()
        pending = nil
        clip = nil
        gaze = (0, 0)
    }

    func clear() {
        interrupt()
        baseline = nil
        userText = nil
        turns.removeAll()
    }

    func sent(text: String, after: String?) {
        interrupt()
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AvatarInstallation.shared.enabled, !UIAccessibility.isReduceMotionEnabled,
              !input.isEmpty, input.utf16.count <= 4096, !input.contains(".docklet/attachments/") else {
            clear()
            return
        }
        baseline = after
        userText = input
        submit(AvatarTurn(user: true, text: input))
    }

    func observe(messages: [ChatMessage], phase: String) {
        guard AvatarInstallation.shared.enabled, !UIAccessibility.isReduceMotionEnabled else { clear(); return }
        if ["failed", "stopped", "dispatch", "disconnected", "connecting"].contains(phase) {
            clear()
            return
        }
        if ["approval", "question"].contains(phase) { interrupt(); return }
        guard let userText, phase == "idle", let reply = messages.last, reply.role == .assistant,
              case let .text(text)? = reply.blocks.last,
              let i = messages.lastIndex(where: { $0.role == .user }),
              messages[i].blocks.contains(where: {
                  if case let .text(body) = $0 { return body.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(userText) }
                  return false
              }) else { return }
        if let baseline {
            guard let before = messages.lastIndex(where: { $0.id == baseline }), before < i else { return }
        }
        self.userText = nil
        self.baseline = nil
        guard !text.isEmpty, text.utf16.count <= 4096 else { clear(); return }
        interrupt()
        submit(AvatarTurn(user: false, text: text))
    }

    func submitGroup(_ input: AvatarDecisionInput) {
        interrupt()
        guard AvatarInstallation.shared.enabled, !UIAccessibility.isReduceMotionEnabled,
              input.scene == "group", input.valid() else { return }
        submit(input)
    }

    private func submit(_ turn: AvatarTurn) {
        turns = Array(turns.suffix(7)) + [turn]
        if let member {
            let history = turns.map { item in
                AvatarDecisionTurn(role: item.role, agent: item.role == "user" ? "user" : member.agent, text: item.text)
            }
            submit(AvatarDecisionInput(scene: "direct", member: member, peers: [], turns: history))
        } else {
            // 兼容尚未绑定身份的旧版普通会话。两题模型始终要求完整成员信息。
            guard !AvatarEngineHost.socialAvailable else { return }
            pending = Task { [weak self, turns] in
                let result = try? await AvatarEngineHost.shared.evaluate(turns)
                guard !Task.isCancelled, AvatarInstallation.shared.enabled else { return }
                self?.clip = result
                self?.deadline = ProcessInfo.processInfo.systemUptime + 1.35
            }
        }
    }

    private func submit(_ input: AvatarDecisionInput) {
        pending = Task { [weak self] in
            guard let choice = try? await AvatarEngineHost.shared.evaluate(input),
                  !Task.isCancelled, AvatarInstallation.shared.enabled, let gaze = choice.gaze(in: input) else { return }
            self?.clip = choice.clip
            self?.gaze = gaze
            self?.deadline = ProcessInfo.processInfo.systemUptime + 0.75 + choice.intensity
        }
    }
}

/// 独立串行执行器，文件校验、模型加载和推理都不会阻塞主线程。
actor AvatarEngineHost {
    static let shared = AvatarEngineHost()
    static let bytes: Int64 = 1_181_189_952
    private static let digest = "c3d4460a98140984b804d22b717b863c985533e7e7a34f41e80d719816cfdf4f"
    private static let directory = URL.applicationSupportDirectory.appending(path: "AvatarDecision", directoryHint: .isDirectory)
    private static let model = directory.appending(path: "Docklet-d1-2B-Daily.gguf")
    private var idle: Task<Void, Never>?
    private var prompt: AvatarDecisionPrompt?
    // 已验证的摘要只对应 Daily。Social 需要有自己的已认证版本，不能按文件名或模型自报字段启用。
    private enum Format { case daily, social }
    private static let registeredFormat = Format.daily
    static let socialAvailable = available && registeredFormat == .social
    #if canImport(AvatarDecision)
    static let available = true
    private var engine: OpaquePointer?
    #else
    static let available = false
    #endif

    private enum Failure: Error { case invalid, unavailable }

    func installed() -> Bool {
        (try? Self.model.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(Self.bytes)
    }

    private func check(_ file: URL) throws {
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(Self.bytes) else { throw Failure.invalid }
        let data = try FileHandle(forReadingFrom: file)
        defer { try? data.close() }
        var hash = SHA256()
        while let block = try data.read(upToCount: 256 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == Self.digest else { throw Failure.invalid }
    }

    func install(_ file: URL, imported: Bool) throws {
        let fs = FileManager.default
        var folder = Self.directory
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let staging = folder.appending(path: UUID().uuidString)
        defer { try? fs.removeItem(at: staging) }
        if imported {
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(Self.bytes) else { throw Failure.invalid }
            try fs.copyItem(at: file, to: staging)
        } else {
            try fs.moveItem(at: file, to: staging)
        }
        try check(staging)
        try Task.checkCancellation()
        unload()
        if fs.fileExists(atPath: Self.model.path) { _ = try fs.replaceItemAt(Self.model, withItemAt: staging) }
        else { try fs.moveItem(at: staging, to: Self.model) }
    }

    func unload() {
        idle?.cancel()
        idle = nil
        #if canImport(AvatarDecision)
        if let engine { avatar_close(engine) }
        engine = nil
        #endif
        prompt = nil
    }

    func remove() throws {
        unload()
        if FileManager.default.fileExists(atPath: Self.model.path) {
            try FileManager.default.removeItem(at: Self.model)
        }
    }

    func load() throws {
        try Task.checkCancellation()
        #if canImport(AvatarDecision)
        if engine == nil {
            try check(Self.model)
            try Task.checkCancellation()
            guard let handle = avatar_open(Self.model.path) else { throw Failure.invalid }
            guard let raw = avatar_questions(handle), let prompt = AvatarDecisionPrompt(metadata: String(cString: raw)),
                  prompt.social == Self.socialAvailable else {
                avatar_close(handle)
                throw Failure.invalid
            }
            engine = handle
            self.prompt = prompt
        }
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.unload()
        }
        #else
        throw Failure.unavailable
        #endif
    }

    func evaluate(_ turns: [AvatarTurn]) throws -> String? {
        guard !Self.socialAvailable else { return nil }
        try load()
        #if canImport(AvatarDecision)
        guard let engine, let prompt else { return nil }
        try Task.checkCancellation()
        return prompt.select(turns) { input in
            if Task.isCancelled { return -1 }
            return Int(avatar_choose(engine, input, 24))
        }
        #else
        return nil
        #endif
    }

    func evaluate(_ input: AvatarDecisionInput) throws -> AvatarDecisionChoice? {
        guard input.valid(), Self.socialAvailable || input.turns.last?.role != "peer" else { return nil }
        try load()
        #if canImport(AvatarDecision)
        guard let engine, let prompt else { return nil }
        try Task.checkCancellation()
        if Self.socialAvailable {
            return prompt.select(input) { text, count in
                if Task.isCancelled { return -1 }
                return Int(avatar_choose(engine, text, Int32(count)))
            }
        }
        let intent = prompt.selectDailyIntent(input.dailyTurns) { text in
            if Task.isCancelled { return -1 }
            return Int(avatar_choose(engine, text, 24))
        }
        guard let intent, intent != "quiet" else { return nil }
        // 单题模型没有朝向信息。使用旧版面向用户的自然幅度，不猜测群内目标。
        return AvatarDecisionChoice(intent: intent, target: "user", intensity: 0.60)
        #else
        return nil
        #endif
    }
}
