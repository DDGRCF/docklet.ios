import SwiftUI

struct ComposerSendButton: View {
    let ready: Bool
    let action: () -> Void

    var body: some View {
        Button("发送", systemImage: "arrow.up", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(SendStyle())
            .disabled(!ready)
            .accessibilityShowsLargeContentViewer()
    }

    private struct SendStyle: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast

        func makeBody(configuration: Configuration) -> some View {
            let pressed = enabled && configuration.isPressed
            configuration.label
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : Color.secondary)
                .frame(width: 36, height: 36)
                .background {
                    if enabled {
                        Circle().fill(SidekickStyle.action)
                    } else {
                        Circle().fill(.primary.opacity(0.07))
                            .overlay {
                                if contrast == .increased { Circle().strokeBorder(.secondary) }
                            }
                    }
                }
                .brightness(pressed ? -0.09 : 0)
                .scaleEffect(pressed && !reduceMotion ? 0.93 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .hoverEffect(.highlight)
        }
    }
}
