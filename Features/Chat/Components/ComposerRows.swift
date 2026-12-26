import SwiftUI

/// 单聊与群聊共用同一排控件。焦点变化只改位置，不重建输入框、菜单和发送手势。
struct ComposerRows<Leading: View, Field: View, Tools: View, Trailing: View>: View {
    let expanded: Bool
    private let leading: Leading
    private let field: Field
    private let tools: Tools
    private let trailing: Trailing
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(expanded: Bool, @ViewBuilder _ leading: () -> Leading, @ViewBuilder field: () -> Field,
         @ViewBuilder tools: () -> Tools, @ViewBuilder trailing: () -> Trailing) {
        self.expanded = expanded
        self.leading = leading()
        self.field = field()
        self.tools = tools()
        self.trailing = trailing()
    }

    var body: some View {
        ComposerLayout(expanded: expanded) {
            field
            HStack(spacing: 0) {
                leading
                if expanded { tools.transition(.opacity) }
                Spacer(minLength: 0)
                trailing
            }
        }
        .animation(reduced ? nil : .easeInOut(duration: 0.2), value: expanded)
    }
}

private struct ComposerLayout: Layout {
    let expanded: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? SidekickStyle.readingWidth, SidekickStyle.readingWidth)
        let sizes = measure(width: width, subviews: subviews)
        let height = expanded ? sizes.field.height + sizes.bar.height : max(sizes.field.height, sizes.bar.height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(width: bounds.width, subviews: subviews)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        subviews[0].place(at: expanded ? CGPoint(x: bounds.midX, y: bounds.minY) : center,
                          anchor: expanded ? .top : .center, proposal: ProposedViewSize(sizes.field))
        subviews[1].place(at: expanded ? CGPoint(x: bounds.midX, y: bounds.maxY) : center,
                          anchor: expanded ? .bottom : .center, proposal: ProposedViewSize(sizes.bar))
    }

    private func measure(width: CGFloat, subviews: Subviews) -> (field: CGSize, bar: CGSize) {
        let fieldWidth = max(0, width - (expanded ? 24 : 96))
        let field = subviews[0].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
        let bar = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return (CGSize(width: fieldWidth, height: field.height), CGSize(width: width, height: bar.height))
    }
}
