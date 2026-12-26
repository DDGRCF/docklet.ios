import SwiftUI
import Observation
import UIKit
import BotMotion
import CoreMotion

/// 系统通知沿用会话的成长阶段与任务图标。
@MainActor
enum PixelImageRenderer {
    static func color(from argb: UInt32) -> Color {
        Color(
            red: Double((argb >> 16) & 0xFF) / 255.0,
            green: Double((argb >> 8) & 0xFF) / 255.0,
            blue: Double(argb & 0xFF) / 255.0
        )
    }

    static func uiColor(from argb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((argb >> 16) & 0xFF) / 255.0,
            green: CGFloat((argb >> 8) & 0xFF) / 255.0,
            blue: CGFloat(argb & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    static func notificationPNG(slot: Int, mood: String = "idle", stage: Int = 0) -> Data? {
        guard let cg = CabinSprites.growth(slot, stage) ?? CabinSprites.frame(slot, CabinSprites.clip(mood), 4) else { return nil }
        let outSize: CGFloat = 192
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outSize, height: outSize), format: format)
        let image = renderer.image { ctx in
            let rect = CGRect(x: 0, y: 0, width: outSize, height: outSize)
            ctx.cgContext.addEllipse(in: rect)
            ctx.cgContext.clip()
            uiColor(from: CabinCatalog.background(slot)).setFill()
            ctx.cgContext.fill(rect)
            ctx.cgContext.interpolationQuality = .high
            UIImage(cgImage: cg).draw(in: rect)
            if let mark = CabinSprites.symbol(mood), let icon = UIImage(systemName: mark) {
                let badge = CGRect(x: 119, y: 20, width: 50, height: 50)
                UIColor.white.setFill()
                ctx.cgContext.fillEllipse(in: badge)
                icon.withTintColor(.systemIndigo, renderingMode: .alwaysOriginal).draw(in: badge)
            }
        }
        return image.pngData()
    }
}

/// 驱动单个会话头像实时互动：盯打字位置、大删惊讶、输入 @ 亮灯泡、点击 Q 弹粒子与三连戳晕眩、发送纸飞机、流式速率与入场转身。
@MainActor @Observable
final class AgentAvatarController {
    private static let burstPool = ["heart", "star", "note", "spark"]

    var frame: AvatarFrame?
    private var performanceUntil = 0.0
    let dialogue = AvatarDialogue()

    var performing: Bool { nowMs < performanceUntil }

    func signature() {
        dialogue.interrupt()
        performanceUntil = nowMs + 1500
    }

    func forgetDialogue() { dialogue.clear() }

    func observe(messages: [ChatMessage], phase: String) {
        dialogue.observe(messages: messages, phase: phase)
    }

    private var lookX: Float = 0
    private var lookY: Float = 0
    private var lastTypeMs: Double = 0
    private var lastDeleteMs: Double = 0
    private var lastIdeaMs: Double = 0
    private var lastStreamMs: Double = 0
    private var streamRate: Float = 0
    private var tapStartMs: Double = 0
    private var tapTimes: [Double] = []
    private var burstKind = "heart"
    private var dizzy = false
    private var sendStartMs: Double = 0
    private var enterStartMs: Double = ProcessInfo.processInfo.systemUptime * 1000
    private var prevLookX: Float = 0
    private var earLag: Float = 0

    private var nowMs: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    func onType(delta: Int, text: String, cursor: Int) {
        let now = nowMs
        lastTypeMs = now
        let ratio: Float = text.isEmpty ? 0.5 : min(1, max(0, Float(cursor) / Float(max(1, text.count))))
        lookX = (ratio - 0.5) * 2.0
        lookY = -0.8
        if delta <= -3 { lastDeleteMs = now }
        if text.hasSuffix("@") || text.hasSuffix("/") { lastIdeaMs = now }
    }

    func onSend(text: String = "", after: String? = nil) {
        dialogue.sent(text: text, after: after)
        sendStartMs = nowMs
        lookX = 0
        lookY = 0
    }

    func onStreamChunk(chars: Int) {
        guard chars > 0 else { return }
        let now = nowMs
        let dt = max(30, now - lastStreamMs)
        lastStreamMs = now
        let instant = min(1, max(0, Float(chars) / Float(dt) * 18.0))
        streamRate = streamRate * 0.55 + instant * 0.45
    }

    @discardableResult
    func tap() -> Bool {
        dialogue.interrupt()
        let now = nowMs
        tapTimes.removeAll { now - $0 > 1100 }
        tapTimes.append(now)
        dizzy = tapTimes.count >= 3
        if !dizzy {
            burstKind = Self.burstPool[Int.random(in: 0..<Self.burstPool.count)]
        }
        tapStartMs = now
        return dizzy
    }

    func hasActiveFx() -> Bool {
        let now = nowMs
        let tapDur: Double = dizzy ? 1200 : 780
        return (tapStartMs > 0 && now - tapStartMs < tapDur) ||
            (sendStartMs > 0 && now - sendStartMs < 860) ||
            (now - enterStartMs < 640) ||
            (now - lastTypeMs < 700)
    }

    func sample() -> StackInteraction {
        let now = nowMs
        let typeAge = now - lastTypeMs
        let typingEnergy: Float = lastTypeMs == 0 ? 0 : max(0, 1 - Float(typeAge) / 900)
        if typeAge > 700 {
            lookX *= 0.88
            lookY *= 0.88
        }
        let targetLag = max(-1, min(1, (lookX - prevLookX) * 2.8))
        earLag = earLag * 0.72 + targetLag * 0.28
        prevLookX = lookX

        let tapDur: Double = dizzy ? 1200 : 780
        let tapAge = now - tapStartMs
        let tapProgress: Float = (tapStartMs > 0 && tapAge < tapDur) ? max(0.01, min(1, Float(tapAge / tapDur))) : 0
        if tapStartMs > 0 && tapAge >= tapDur {
            tapStartMs = 0
            dizzy = false
        }

        let sendAge = now - sendStartMs
        let sendProgress: Float = (sendStartMs > 0 && sendAge < 860) ? max(0.01, min(1, Float(sendAge / 860))) : 0
        if sendStartMs > 0 && sendAge >= 860 { sendStartMs = 0 }

        let streamAge = now - lastStreamMs
        if streamAge > 400 { streamRate *= 0.85 }

        let enterAge = now - enterStartMs
        let enterProgress: Float = enterAge < 640 ? max(0, min(1, Float(enterAge / 640))) : 1

        let hour = Calendar.current.component(.hour, from: Date())
        let sleepy = (0...4).contains(hour)

        return StackInteraction(
            lookX: lookX,
            lookY: lookY,
            typingEnergy: typingEnergy,
            surprised: lastDeleteMs > 0 && now - lastDeleteMs < 520,
            triggerIdea: lastIdeaMs > 0 && now - lastIdeaMs < 1100,
            tapProgress: tapProgress,
            burstKind: burstKind,
            dizzy: dizzy && tapProgress > 0,
            sendProgress: sendProgress,
            streamRate: streamRate,
            earLag: earLag,
            enterProgress: enterProgress,
            sleepy: sleepy
        )
    }
}

@MainActor private final class AvatarMotion {
    static let shared = AvatarMotion()
    private let sensor = CMMotionManager()
    private var count = 0
    private var balance = AvatarBalance()
    private var orientation: UIDeviceOrientation = .unknown

    func acquire() {
        count += 1
        guard count == 1, sensor.isDeviceMotionAvailable else { return }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        sensor.deviceMotionUpdateInterval = 1 / 25
        sensor.startDeviceMotionUpdates()
    }

    func release() {
        count -= 1
        guard count == 0, sensor.isDeviceMotionAvailable else { return }
        sensor.stopDeviceMotionUpdates()
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        balance = AvatarBalance()
    }

    func sample() -> AvatarBalance {
        guard let input = sensor.deviceMotion else { return balance }
        let device = UIDevice.current.orientation
        if device.isValidInterfaceOrientation && device != orientation {
            orientation = device
            balance = AvatarBalance()
        }
        func axes(_ x: Double, _ y: Double) -> (Double, Double) {
            switch orientation {
            case .landscapeLeft: (-y, x)
            case .landscapeRight: (y, -x)
            case .portraitUpsideDown: (-x, -y)
            default: (x, y)
            }
        }
        let g = axes(input.gravity.x, input.gravity.y)
        let a = axes(input.userAcceleration.x, input.userAcceleration.y)
        balance.sample(t: input.timestamp, gravityX: g.0, gravityY: g.1, ax: a.0, ay: a.1, az: input.userAcceleration.z)
        return balance
    }
}

struct AvatarFrame {
    let portrait: Int
    let seed: Int32
    let image: UIImage
    var x = 0.0, y = 0.0
    var tilt = 0.0
    var mark: String?
}

struct AgentAvatar: View {
    let identity: AgentIdentity
    let size: CGFloat
    var phase = "still"
    var yawOverride: Float?
    var controller: AgentAvatarController?
    var mirror = false
    var badge = false
    var previewStage: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @State private var current: AvatarFrame?

    private var live: Bool {
        !reduced && scene == .active && phase != "still" && previewStage == nil && yawOverride == nil
    }

    private var fallback: UIImage? {
        let slot = identity.portrait
        if let yawOverride, let image = CabinSprites.frame(slot, .orbit, Int((yawOverride * 8 / Float.pi).rounded())) {
            return UIImage(cgImage: image)
        }
        guard let image = CabinSprites.growth(slot, previewStage ?? identity.growth.stage) else { return nil }
        return UIImage(cgImage: image)
    }

    private var displayed: AvatarFrame? {
        guard live, let frame = mirror ? controller?.frame : current,
              frame.portrait == identity.portrait, frame.seed == identity.growth.seed else { return nil }
        return frame
    }

    var body: some View {
        let frame = displayed
        ZStack(alignment: .topTrailing) {
            if let image = frame?.image ?? fallback {
                Image(uiImage: image).resizable().interpolation(.high)
                    .rotationEffect(.radians(frame?.tilt ?? 0))
                    .offset(x: CGFloat(frame?.x ?? 0) * min(6, size * 0.1), y: CGFloat(frame?.y ?? 0) * min(4, size * 0.09))
            } else {
                AgentIcon(tool: identity.tool, size: size * 0.78)
            }
            if let mark = frame?.mark ?? CabinSprites.symbol(phase) {
                Image(systemName: mark)
                    .symbolRenderingMode(.palette).foregroundStyle(.white, SidekickStyle.accent)
                    .font(.system(size: size * 0.35, weight: .bold))
                    .shadow(color: .black.opacity(0.3), radius: 1)
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if badge {
                AgentIcon(tool: identity.tool, size: min(17, size * 0.38)).padding(1.5)
                    .background(SidekickStyle.surface, in: Circle()).offset(x: 2, y: 2)
            }
        }
        .accessibilityHidden(true)
        .task(id: badge && controller != nil && live) {
            guard badge, controller != nil, live, AvatarInstallation.shared.enabled else { return }
            try? await AvatarEngineHost.shared.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            if badge && controller != nil { AvatarInstallation.shared.unload() }
        }
        .task(id: "\(identity.portrait)/\(identity.growth.record)/\(phase)/\(live)/\(mirror)") {
            guard !mirror else { return }
            guard live else { current = nil; controller?.frame = nil; return }
            let motion = AvatarMotion.shared
            motion.acquire()
            defer {
                motion.release()
                controller?.frame = nil
            }
            while !Task.isCancelled {
                if let frame = render(motion.sample()) {
                    current = frame
                    controller?.frame = frame
                }
                do { try await Task.sleep(for: .milliseconds(phase == "stopped" ? 240 : 78)) }
                catch { break }
            }
        }
    }

    private func render(_ motion: AvatarBalance) -> AvatarFrame? {
        let slot = identity.portrait
        let seed = identity.growth.seed
        let elapsed = ProcessInfo.processInfo.systemUptime + Double(UInt32(bitPattern: seed) % 5000) / 1000
        let interaction = controller?.sample() ?? StackInteraction()
        let speed = 1.0 + Double(interaction.streamRate) * 0.35
        var action = phase
        var step = Int((elapsed / 0.078) + (speed - 1) * elapsed.truncatingRemainder(dividingBy: 1.25) / 0.078)
        var mark = CabinSprites.symbol(phase)
        let allowsTouch = !["approval", "question", "failed", "dispatch", "stopped", "summarizing"].contains(phase)
        if allowsTouch && controller?.performing == true {
            action = CabinSprites.signature(slot)
            mark = CabinSprites.signatureMark(slot)
        } else if allowsTouch && interaction.tapProgress > 0 {
            action = interaction.dizzy ? "spin" : "shy"
            mark = interaction.dizzy ? "star.circle.fill" : "heart.circle.fill"
            step = Int(interaction.tapProgress * 15)
        } else if allowsTouch && interaction.sendProgress > 0 {
            action = "wave"
            mark = "paperplane.circle.fill"
        } else if allowsTouch, interaction.typingEnergy <= 0, let intention = controller?.dialogue.action {
            action = intention
            mark = CabinSprites.symbol(intention)
        } else if phase == "idle" {
            if interaction.typingEnergy > 0 {
                action = interaction.lookX < 0 ? "peek" : "peek_right"
                if interaction.surprised { mark = "exclamationmark.circle.fill" }
                if interaction.triggerIdea { mark = "lightbulb.circle.fill" }
            } else if abs(motion.depth) > 0.18 {
                action = CabinCatalog.grounded(slot) ? "walk" : "wave"
            } else if abs(motion.x) > 0.4 {
                action = motion.x > 0 ? "peek_right" : "peek"
            } else {
                let beat = Int(elapsed / 1.25) % 10
                if beat == 4 {
                    switch identity.growth.preference {
                    case .study: action = "read"
                    case .train: action = "jump"
                    case .bond: action = "wave"
                    case nil: action = "peek"
                    }
                } else if interaction.sleepy && beat > 4 {
                    action = "stopped"
                    mark = "moon.zzz.fill"
                } else if beat == 8 {
                    action = "peek_right"
                }
            }
        }

        let still = action == "idle" && identity.growth.stage > 0 || action == "stopped"
        let image = still ? CabinSprites.growth(slot, identity.growth.stage)
            : CabinSprites.frame(slot, CabinSprites.clip(action), step)
        guard let image else { return nil }
        let sway = still ? 0.16 * sin(elapsed * 2.2) : 0
        let strength = 0.86 + Double(UInt32(bitPattern: seed) % 24) / 100
        let reacting = controller?.dialogue.action == action
        let focusX = reacting ? (controller?.dialogue.lookX ?? 0) : 0
        let focusY = reacting ? (controller?.dialogue.lookY ?? 0) : 0
        let x = max(-1, min(1, motion.x * strength + focusX))
        let y = max(-1, min(1, motion.y + sway - motion.depth * 0.55 + focusY))
        return AvatarFrame(portrait: slot, seed: seed, image: UIImage(cgImage: image),
                           x: x, y: y, tilt: x * 0.14, mark: mark)
    }
}

struct AgentIconOrAvatar: View {
    let tool: String
    let identity: AgentIdentity?
    var iconSize: CGFloat = 22
    var avatarSize: CGFloat = 26
    var phase: String = "idle"
    var controller: AgentAvatarController?
    var mirror = false
    var badge = false

    var body: some View {
        if let identity {
            AgentAvatar(identity: identity, size: avatarSize, phase: phase, controller: controller, mirror: mirror, badge: badge)
        } else {
            AgentIcon(tool: tool, size: iconSize)
        }
    }
}
