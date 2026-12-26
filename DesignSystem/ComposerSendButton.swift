import SwiftUI

struct ComposerSendButton: View {
    let ready: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(ready ? Color.white : .secondary).frame(width: 36, height: 36)
                .background {
                    if ready { Circle().fill(SidekickStyle.action) }
                    else { Circle().fill(.primary.opacity(0.07)) }
                }
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.disabled(!ready).accessibilityLabel("发送")
    }
}
