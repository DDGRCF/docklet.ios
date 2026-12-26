import SwiftUI

/// 轻点发送，长按排队。进入计时后提前松手或滑出按钮只会取消，不再转为轻点。
struct QueueSendButton: View {
    let steer: Bool
    let send: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @GestureState private var touching = false
    @State private var began: Date?
    @State private var cancelled = false
    @State private var counting = false
    @State private var progress: CGFloat = 0

    var body: some View {
        Image(systemName: counting ? "clock" : "arrow.up")
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(SidekickStyle.action, in: Circle())
            .frame(width: 44, height: 44)
            .overlay {
                Circle().trim(from: 0, to: progress)
                    .stroke(SidekickStyle.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(1)
            }
            .contentShape(Rectangle())
            .gesture(press)
            .task(id: began) {
                guard let start = began else { return }
                do {
                    try await Task.sleep(for: .milliseconds(180))
                    guard touching, !cancelled, start == began else { return }
                    counting = true
                    withAnimation(reduced ? nil : .linear(duration: 0.55)) { progress = 1 }
                    try await Task.sleep(for: .milliseconds(550))
                    guard touching, !cancelled, start == began, scene == .active else { return }
                    cancel()
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                    send(true)
                } catch { return }
            }
            .onChange(of: touching) { _, pressed in
                if !pressed { cancel(); cancelled = false }
            }
            .onChange(of: scene) { _, phase in
                if phase != .active && touching { cancel() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(steer ? NSLocalizedString("插话", comment: "") : NSLocalizedString("发送", comment: "")))
            .accessibilityHint("长按排队")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { send(false) }
            .accessibilityAction(named: Text("排队发送")) { send(true) }
    }

    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, value, _ in value = true }
            .onChanged { value in
                guard !cancelled else { return }
                if !contains(value.location) { cancel() }
                else if began == nil { began = value.time }
            }
            .onEnded { value in
                guard let start = began, !cancelled, !counting, scene == .active,
                      contains(value.location), value.time.timeIntervalSince(start) < 0.18 else { return }
                send(false)
            }
    }

    private func contains(_ point: CGPoint) -> Bool {
        CGRect(x: 0, y: 0, width: 44, height: 44).contains(point)
    }

    private func cancel() {
        began = nil
        counting = false
        progress = 0
        cancelled = true
    }
}
