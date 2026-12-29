import BotMotion
import SwiftUI

struct AvatarInspector: View {
    let identity: AgentIdentity
    let size: CGFloat
    @Binding var pose: AvatarInspection
    let openRoom: () -> Void

    @State private var controller = AgentAvatarController()
    @GestureState private var rotation: Float = 0
    @GestureState private var pinch: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    static let stages = ["young", "growing", "mature", "awake", "mythic"]
    private let actions = ["idle", "wave", "jump", "thinking", "shy", "spin", "working",
                           "approval", "question", "done", "failed", "stopped", "read", "love"]
    private var name: LocalizedStringKey { LocalizedStringKey("avatar." + CabinCatalog.name(identity.portrait)) }
    private var stage: String {
        NSLocalizedString("avatar." + Self.stages[pose.stage ?? identity.growth.stage], comment: "")
    }
    private var viewingDescription: String {
        guard pose.yaw != 0 else { return stage }
        let degrees = Int((pose.yaw * 180 / .pi).rounded())
        return String(format: NSLocalizedString("avatar.view_angle", comment: ""), stage, degrees)
    }

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(name).font(.title3.weight(.semibold))
                    Spacer(minLength: 0)
                    Text(verbatim: stage).font(.subheadline.weight(.medium))
                        .foregroundStyle(pose.stage == nil ? Color.secondary : SidekickStyle.accent)
                }
                .padding(.horizontal, 20).padding(.top, 18)
                .accessibilityHidden(true)
                artwork
                commands.padding(.bottom, 14)
            }
            .background { backdrop }
            .clipShape(.rect(cornerRadius: 28))
            Text("avatar.inspector_hint")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 8)
        }
        .task(id: pose.playback?.id) {
            guard let playback = pose.playback else { return }
            if playback.action == "signature" { controller.signature() }
            if playback.action == "tap" { controller.tap() }
            do { try await Task.sleep(for: .milliseconds(playback.action == "tap" ? 1250 : 1550)) }
            catch { return }
            if pose.playback?.id == playback.id { pose.playback = nil }
        }
    }

    private var backdrop: some View {
        let color = PixelImageRenderer.color(from: CabinCatalog.background(identity.portrait))
        let dark = scheme == .dark
        return ZStack {
            SidekickStyle.sidebar
            LinearGradient(colors: [color.opacity(dark ? 0.10 : 0.9), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color.white.opacity(dark ? 0.14 : 0.8), color.opacity(dark ? 0.07 : 0.45), .clear],
                           center: .center, startRadius: 0, endRadius: size * 0.72)
        }
        .animation(reduced ? nil : .smooth(duration: 0.28), value: identity.portrait)
    }

    private var artwork: some View {
        let angle = pose.yaw + rotation
        let scale = pose.magnified(by: pinch)
        return ZStack {
            Ellipse()
                .fill(.black.opacity(scheme == .dark ? 0.34 : 0.12))
                .frame(width: size * 0.42, height: size * 0.045)
                .blur(radius: size * 0.028)
                .offset(y: size * 0.35)
            portrait(angle: angle)
                .id(identity.portrait)
                .transition(.opacity)
        }
        .animation(reduced ? nil : .easeInOut(duration: 0.18), value: identity.portrait)
        .scaleEffect(scale)
        .frame(maxWidth: .infinity, minHeight: size, maxHeight: size)
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .updating($rotation) { value, state, _ in state = AvatarInspection.rotation(for: value.translation) }
            .onEnded { pose.rotate(by: AvatarInspection.rotation(for: $0.translation)) })
        .simultaneousGesture(MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { pose.zoom = pose.magnified(by: $0.magnification) })
        .onTapGesture(count: 2) { performOrReset() }
        .onTapGesture { if !pose.adjusted && pose.stage == nil { pose.play("tap") } }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("avatarPreview")
        .accessibilityLabel(Text(name))
        .accessibilityValue(Text(verbatim: viewingDescription))
        .accessibilityHint(pose.adjusted ? Text("avatar.recenter") : Text("avatar.signature"))
        .accessibilityAction { performOrReset() }
        .accessibilityAdjustableAction { direction in
            pose.rotate(by: direction == .increment ? .pi / 8 : -.pi / 8)
        }
        .accessibilityAction(named: Text("avatar.recenter")) { pose.recenter() }
    }

    @ViewBuilder private func portrait(angle: Float) -> some View {
        let action = pose.playback?.action
        let interacting = action == "signature" || action == "tap"
        if reduced, angle == 0, let action,
           let frame = CabinSprites.frame(identity.portrait, CabinSprites.clip(action == "tap" ? "shy" : action), 8) {
            // 在「减少动态效果」下只展示用户选择的代表帧。
            Image(decorative: frame, scale: 1).resizable().interpolation(.high)
                .frame(width: size, height: size)
        } else {
            AgentAvatar(identity: identity, size: size, phase: interacting ? "idle" : (action ?? "still"),
                        yawOverride: angle == 0 ? nil : angle, controller: interacting ? controller : nil,
                        previewStage: pose.stage)
                .id(pose.playback?.id)
        }
    }

    private var commands: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(actions, id: \.self) { action in
                        Button(LocalizedStringKey("avatar." + action)) { pose.play(action) }
                    }
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("avatar.motion", systemImage: "play.fill").fixedSize()
                        Image(systemName: "play.fill")
                    }
                }
                .menuStyle(.button)
                .accessibilityLabel("avatar.motion")
                .accessibilityIdentifier("avatarMotion")
                Button(action: performOrReset) {
                    if pose.adjusted {
                        Label("avatar.recenter", systemImage: "arrow.counterclockwise")
                    } else {
                        Label("avatar.signature", systemImage: "sparkles")
                    }
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("avatarPerformOrReset")
                .help(pose.adjusted ? Text("avatar.recenter") : Text("avatar.signature"))
                Button("avatar.room", systemImage: "circle.hexagongrid", action: openRoom)
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("avatarPlayroom")
                    .help("avatar.room")
            }
            .buttonStyle(.glass).controlSize(.large)
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .padding(.horizontal, 12)
    }

    private func performOrReset() {
        if pose.adjusted { pose.recenter() }
        else { pose.play("signature") }
    }
}
