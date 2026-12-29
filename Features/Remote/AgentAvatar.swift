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

    // 角标下方始终是白底，深色模式也要保留足够的图形对比。
    static func markColor(_ phase: String) -> UIColor {
        switch phase {
        case "approval", "question": UIColor(red: 0.59, green: 0.32, blue: 0.04, alpha: 1)
        case "failed": UIColor(red: 0.76, green: 0.14, blue: 0.19, alpha: 1)
        case "done": UIColor(red: 0.02, green: 0.44, blue: 0.31, alpha: 1)
        default: UIColor(SidekickStyle.ink)
        }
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
                icon.withTintColor(markColor(mood), renderingMode: .alwaysOriginal).draw(in: badge)
            }
        }
        return image.pngData()
    }
}

private struct AvatarInteraction {
    var lookX: Float = 0
    var typingEnergy: Float = 0
    var surprised = false
    var triggerIdea = false
    var tapProgress: Float = 0
    var dizzy = false
    var sendProgress: Float = 0
    var streamRate: Float = 0
    var sleepy = false
}

/// 同一会话的头像与镜像共享交互时钟。
@MainActor @Observable
final class AgentAvatarController {
    let dialogue = D3Dialogue()
    var frame: AvatarFrame?
    private var signatureStart: Double?

    var signatureFrame: Int? {
        guard let signatureStart else { return nil }
        let progress = (nowMs - signatureStart) / 1500
        guard (0..<1).contains(progress) else { return nil }
        return Int(progress * 16)
    }

    func signature() {
        dialogue.interrupt()
        signatureStart = nowMs
    }

    private var lookX: Float = 0
    private var lastTypeMs: Double = 0
    private var lastDeleteMs: Double = 0
    private var lastIdeaMs: Double = 0
    private var lastStreamMs: Double = 0
    private var streamRate: Float = 0
    private var tapStartMs: Double = 0
    private var tapTimes: [Double] = []
    private var dizzy = false
    private var sendStartMs: Double = 0

    private var nowMs: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    func onType(delta: Int, text: String, cursor: Int) {
        if !text.isEmpty { dialogue.interrupt() }
        let now = nowMs
        lastTypeMs = text.isEmpty ? 0 : now
        let ratio: Float = text.isEmpty ? 0.5 : min(1, max(0, Float(cursor) / Float(max(1, text.count))))
        lookX = (ratio - 0.5) * 2.0
        if delta <= -3 { lastDeleteMs = now }
        if text.hasSuffix("@") || text.hasSuffix("/") { lastIdeaMs = now }
    }

    func onSend() {
        dialogue.interrupt()
        sendStartMs = nowMs
        lastTypeMs = 0
        lookX = 0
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
        signatureStart = nil
        tapStartMs = now
        return dizzy
    }

    fileprivate func sample() -> AvatarInteraction {
        let now = nowMs
        let typeAge = now - lastTypeMs
        let typingEnergy: Float = lastTypeMs == 0 ? 0 : max(0, 1 - Float(typeAge) / 900)
        if typeAge > 700 {
            lookX *= 0.88
        }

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

        let hour = Calendar.current.component(.hour, from: Date())
        let sleepy = (0...4).contains(hour)

        return AvatarInteraction(
            lookX: lookX,
            typingEnergy: typingEnergy,
            surprised: lastDeleteMs > 0 && now - lastDeleteMs < 520,
            triggerIdea: lastIdeaMs > 0 && now - lastIdeaMs < 1100,
            tapProgress: tapProgress,
            dizzy: dizzy && tapProgress > 0,
            sendProgress: sendProgress,
            streamRate: streamRate,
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

    private var stillImage: UIImage? {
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
            if let image = frame?.image ?? stillImage {
                Image(uiImage: image).resizable().interpolation(.high)
                    .rotationEffect(.radians(frame?.tilt ?? 0))
                    .offset(x: CGFloat(frame?.x ?? 0) * min(6, size * 0.1), y: CGFloat(frame?.y ?? 0) * min(4, size * 0.09))
            } else {
                AgentIcon(tool: identity.tool, size: size * 0.78)
            }
            if let mark = frame?.mark ?? CabinSprites.symbol(phase) {
                let diameter = min(36, max(12, size * 0.36))
                Image(systemName: mark)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(Color(uiColor: PixelImageRenderer.markColor(phase)))
                    .font(.system(size: diameter * (mark.hasSuffix(".circle.fill") ? 0.88 : 0.62), weight: .semibold))
                    .frame(width: diameter, height: diameter)
                    .background(.white, in: Circle())
                    .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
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
        let interaction = controller?.sample() ?? AvatarInteraction()
        let speed = 1.0 + Double(interaction.streamRate) * 0.35
        var action = phase
        var gaze = (x: 0.0, y: 0.0)
        var step = Int((elapsed / 0.078) + (speed - 1) * elapsed.truncatingRemainder(dividingBy: 1.25) / 0.078)
        var mark = CabinSprites.symbol(phase)
        let allowsTouch = !["approval", "question", "failed", "dispatch", "stopped", "summarizing"].contains(phase)
        if allowsTouch, let frame = controller?.signatureFrame {
            action = "signature"
            step = frame
            mark = CabinSprites.signatureMark(slot)
        } else if allowsTouch && interaction.tapProgress > 0 {
            action = interaction.dizzy ? "spin" : "shy"
            mark = interaction.dizzy ? "star.circle.fill" : "heart.circle.fill"
            step = Int(interaction.tapProgress * 15)
        } else if allowsTouch && interaction.sendProgress > 0 {
            action = "wave"
            mark = "paperplane.circle.fill"
        } else if allowsTouch, interaction.typingEnergy == 0, let model = controller?.dialogue.frame {
            action = model.reaction.action
            step = model.step
            gaze = (model.reaction.x, model.reaction.y)
            mark = CabinSprites.symbol(action) ?? mark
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
        let x = max(-1, min(1, motion.x * strength + gaze.x))
        let y = max(-1, min(1, motion.y + sway - motion.depth * 0.55 + gaze.y))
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
