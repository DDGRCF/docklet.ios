import SwiftUI

struct DraftStrip<Progress: View>: View {
    let chat: RemoteChat
    let jump: (String) -> Void
    @ViewBuilder let progress: () -> Progress
    @Environment(PreviewRouter.self) private var previews

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if let quote = chat.quote {
                        HStack(spacing: 4) {
                            Button {
                                previews.show(NSLocalizedString("引用原文", comment: "")) {
                                    QuotePreview(text: quote.markdown, canLocate: chat.timeline.messages.contains { $0.id == quote.id },
                                                 locate: { jump(quote.id) }) { excerpt in
                                        guard chat.quote?.id == quote.id, chat.quote?.markdown == quote.markdown else { return }
                                        chat.quote = ChatMessage(id: quote.id, role: quote.role, blocks: [.text(excerpt)])
                                    }
                                }
                            } label: {
                                Label {
                                    Text(verbatim: quote.markdown).lineLimit(1).truncationMode(.tail)
                                } icon: { Image(systemName: "quote.opening").foregroundStyle(SidekickStyle.accent) }
                            }.accessibilityIdentifier("inspectQuote")
                            remove("取消引用", id: "removeQuote") { chat.quote = nil }
                        }
                        .containerRelativeFrame(.horizontal) { width, _ in
                            chat.progress == nil && chat.message.files.isEmpty && chat.message.references.isEmpty ? max(0, width - 16) : width * 0.62
                        }
                        .padding(.leading, 12)
                        .background(.primary.opacity(0.045), in: .rect(cornerRadius: 13)).id("quote")
                    }
                    if let transfer = chat.progress {
                        progress().frame(width: 260).id(transfer.id)
                    }
                    ForEach(chat.message.references) { ref in
                        HStack(spacing: 4) {
                            AgentIcon(tool: ref.tool, size: 18)
                            Text(verbatim: ref.title).lineLimit(1).frame(maxWidth: 170)
                            Image(systemName: "eye").accessibilityLabel("只读引用")
                            remove("移除", id: "removeAgent-" + ref.id) { chat.message.references.removeAll { $0.id == ref.id } }
                        }
                        .padding(.leading, 12)
                        .background(SidekickStyle.accent.opacity(0.08), in: .capsule)
                    }
                    ForEach(chat.message.files, id: \.self) { path in
                        HStack(spacing: 0) {
                            Button {
                                previews.workspace(chat, path: path)
                            } label: {
                                Label((path as NSString).lastPathComponent, systemImage: "doc")
                                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 190)
                            }
                            .accessibilityLabel(Text(verbatim: path))
                            .accessibilityIdentifier("previewFile-" + path)
                            remove("移除", id: "removeFile-" + path) { chat.message.files.removeAll { $0 == path } }
                        }
                        .padding(.leading, 12)
                        .background(.primary.opacity(0.045), in: .capsule)
                    }
                }.font(.subheadline).buttonStyle(.plain)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: chat.progress?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: chat.quote?.id) { _, id in if id != nil { proxy.scrollTo("quote", anchor: .leading) } }
        }
    }

    private func remove(_ label: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark").foregroundStyle(.secondary) }
            .buttonStyle(MessageButtonStyle(size: 12)).accessibilityLabel(Text(label)).accessibilityIdentifier(id)
    }
}

struct QuotePreview: View {
    let text: String
    let canLocate: Bool
    let locate: () -> Void
    let select: (String) -> Void
    @Environment(PreviewRouter.self) private var previews
    @State private var selectedText = ""

    var body: some View {
        VStack {
            QuoteReader(text: text, selectedText: $selectedText).padding(.horizontal, 14)
            if !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("仅引用所选内容") {
                    let excerpt = selectedText
                    previews.dismiss { select(excerpt) }
                }.buttonStyle(.borderedProminent).padding(.bottom)
            }
        }
        .toolbar {
            if canLocate {
                ToolbarItem(placement: .primaryAction) {
                    Button("定位原文") { previews.dismiss { locate() } }
                }
            }
        }
    }
}

/// 选区对应同一份只读正文，避免输入法修改摘录或改变 Swift 字符串的索引。
private struct QuoteReader: UIViewRepresentable {
    let text: String
    @Binding var selectedText: String

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selectedText) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        let selection: Binding<String>
        init(selection: Binding<String>) { self.selection = selection }
        func textViewDidChangeSelection(_ textView: UITextView) {
            let value = textView.selectedTextRange.flatMap { textView.text(in: $0) } ?? ""
            if selection.wrappedValue != value { selection.wrappedValue = value }
        }
    }
}
