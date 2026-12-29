import SwiftUI

struct GroupTaskCard: View {
    let prompt: GroupTaskPrompt
    @State private var expanded = false

    private var expandable: Bool {
        prompt.review && !prompt.pending && (prompt.lookup == nil || !prompt.replies.isEmpty)
    }

    private var title: String {
        if !prompt.roles.isEmpty { return NSLocalizedString("群聊分工已更新", comment: "") }
        if prompt.pending { return NSLocalizedString("等待同伴交付", comment: "") }
        if !prompt.review { return NSLocalizedString("群聊任务", comment: "") }
        let peers = prompt.replies.map(\.author).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return ([NSLocalizedString("接话", comment: "")] + peers).joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    Image(systemName: prompt.lookup == nil ? "bubble.left.and.bubble.right" : "clock.arrow.circlepath")
                    if let lookup = prompt.lookupTitle {
                        Text(verbatim: lookup).lineLimit(1)
                    } else {
                        Text(verbatim: ([prompt.member, title] + (prompt.review || prompt.role.isEmpty ? [] : [prompt.role]))
                            .joined(separator: " · ")).lineLimit(2)
                    }
                    if expandable {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .frame(minHeight: expandable ? 44 : 24)
            }
            .buttonStyle(.plain).disabled(!expandable)
            if !prompt.review || expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !prompt.question.isEmpty { Text(verbatim: prompt.question) }
                    ForEach(prompt.files.indices, id: \.self) { i in
                        Label(prompt.files[i], systemImage: "paperclip").font(.subheadline)
                    }
                    if !prompt.missing.isEmpty {
                        Text(verbatim: NSLocalizedString("未能参与", comment: "") + " · " + prompt.missing.joined(separator: " · "))
                            .font(.subheadline)
                    }
                    ForEach(prompt.roles.indices, id: \.self) { i in
                        let row = prompt.roles[i]
                        LabeledContent(row.author, value: row.text).font(.subheadline)
                    }
                    ForEach(prompt.replies.indices, id: \.self) { i in
                        let row = prompt.replies[i]
                        Text(verbatim: row.author).font(.caption.bold())
                        Text(verbatim: row.text)
                    }
                }
                .textSelection(.enabled).padding(14)
                .background(SidekickStyle.prompt, in: .rect(cornerRadius: 18))
            }
        }
        .padding(.leading, 32).frame(maxWidth: .infinity, alignment: .trailing)
    }
}
