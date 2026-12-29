import SwiftUI
import UIKit

/// 只给文字附加颜色。组合输入期间不重写 textStorage 或移动选区。
struct GroupDraftField: UIViewRepresentable {
    @Binding var text: String
    @Binding var cursor: Int
    @Binding var focused: Bool
    let names: [String: String]
    let enabled: Bool

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var field: GroupDraftField
        var updating = false

        init(_ field: GroupDraftField) { self.field = field }

        func textViewDidBeginEditing(_ view: UITextView) {
            if !updating { field.focused = true }
        }

        func textViewDidEndEditing(_ view: UITextView) {
            if !updating { field.focused = false }
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            if !updating { field.cursor = view.markedTextRange == nil && view.selectedRange.length == 0 ? view.selectedRange.location : -1 }
        }

        func textViewDidChange(_ view: UITextView) {
            guard !updating else { return }
            field.text = view.text
            field.cursor = view.markedTextRange == nil ? view.selectedRange.location : -1
            highlight(view)
        }

        func highlight(_ view: UITextView) {
            guard view.markedTextRange == nil, let text = view.text else { return }
            let storage = view.textStorage
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: UIColor.label, range: NSRange(location: 0, length: storage.length))
            for mark in GroupMentions(field.names).ranges(text) where field.names[mark.tool] != nil {
                storage.addAttribute(.foregroundColor, value: UIColor(SidekickStyle.accent), range: NSRange(mark.range, in: text))
            }
            storage.endEditing()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.autocorrectionType = .no
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityIdentifier = "groupDraft"
        view.accessibilityLabel = NSLocalizedString("发消息，或 @ 成员", comment: "")
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.updating = true
        defer { coordinator.updating = false }
        let changed = coordinator.field.names != names
        coordinator.field = self
        view.isEditable = enabled
        if view.text != text && view.markedTextRange == nil {
            view.text = text
            view.selectedRange = NSRange(location: min(text.utf16.count, max(0, cursor)), length: 0)
            coordinator.highlight(view)
        } else if changed { coordinator.highlight(view) }
        if focused && enabled && !view.isFirstResponder { view.becomeFirstResponder() }
        else if !focused && view.isFirstResponder { view.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let line = uiView.font?.lineHeight ?? 22
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(ceil(6 * line), max(ceil(line), height)))
    }
}
