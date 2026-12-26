import SwiftUI

struct ConversationSearch: View {
    @Binding var query: String
    @Binding var position: Int
    let count: Int
    let close: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 6))
        layout {
            TextField("搜索消息或代码", text: $query)
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .onSubmit { focused = false }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("messageQuery")
            HStack(spacing: 0) {
                if !query.isEmpty {
                    Text(count == 0 ? NSLocalizedString("无匹配", comment: "") : "\(position + 1)/\(count)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                        .accessibilityIdentifier("messageCount")
                }
                Group {
                    Button("较早的匹配", systemImage: "chevron.up") {
                        if count > 1 { position = (position + 1) % count }
                    }
                    .accessibilityIdentifier("previousMessageMatch")
                    Button("较新的匹配", systemImage: "chevron.down") {
                        if count > 1 { position = (position + count - 1) % count }
                    }
                    .accessibilityIdentifier("nextMessageMatch")
                }
                .disabled(count < 2)
                Button("结束搜索", systemImage: "xmark.circle.fill", action: close)
                    .accessibilityIdentifier("closeMessageSearch")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(MessageButtonStyle())
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .frame(minHeight: 48)
        .background(.bar)
        .onAppear { focused = true }
    }
}
