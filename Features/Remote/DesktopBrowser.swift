import SwiftUI

private extension DesktopOffer.Mode {
    var label: LocalizedStringKey {
        switch self {
        case .attach: "连接终端"
        case .wait: "等待接管"
        case .resume: "恢复会话"
        case .view: "仅查看"
        }
    }

    var hint: LocalizedStringKey {
        switch self {
        case .attach: "与电脑共享同一个终端。解除接管后，电脑上的会话继续运行。"
        case .wait: "请先在电脑上退出这个会话。检测到退出后，你可以在此确认恢复。"
        case .resume: "原进程已退出。恢复会在原目录中启动新的工作会话。"
        case .view: "无法确认唯一的工作会话，暂时只能查看。"
        }
    }
}

struct DesktopBrowser: View {
    let space: RemoteWorkspace
    @Binding var submitting: Bool
    let finish: () -> Void
    @State private var search = ""
    @State private var rows = [DesktopOffer]()
    @State private var loading = false
    @State private var problem: String?
    @State private var reload = 0

    var body: some View {
        let matches = rows.filter { $0.matches(search) }
        Section {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索工具、标题或目录", text: $search)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if loading { ProgressView().controlSize(.small) }
                else {
                    Button("刷新桌面会话", systemImage: "arrow.clockwise") { reload += 1 }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
                }
            }
            if let problem { Text(verbatim: problem).foregroundStyle(.red) }
            else if !loading && matches.isEmpty {
                if rows.isEmpty {
                    ContentUnavailableView("未找到桌面会话", systemImage: "desktopcomputer",
                        description: Text("请在已授权的工作区中运行 Agent，然后刷新。"))
                } else { ContentUnavailableView.search(text: search) }
            }
            if let link = space.link {
                ForEach(matches) { offer in
                    NavigationLink {
                        DesktopDetail(space: space, client: DesktopCandidates(link: link), submitting: $submitting,
                                      finish: finish, offer: offer)
                    } label: {
                        HStack(spacing: 12) {
                            AgentIcon(tool: offer.entry.tool, size: 28)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: offer.entry.label).font(.headline).lineLimit(2)
                                Text(verbatim: offer.entry.cwd).font(.footnote).lineLimit(1)
                                    .truncationMode(.middle).foregroundStyle(.secondary)
                                Text(offer.mode.label).font(.caption.weight(.medium)).foregroundStyle(SidekickStyle.accent)
                            }
                        }.padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("desktopOffer")
                }
            }
        } footer: { Text("仅显示未接入工作站的实例。搜索在本机完成。") }
        .task(id: reload) {
            rows = []
            problem = nil
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                guard let link = space.link else { throw LinkError.offline }
                let items = try await DesktopCandidates(link: link).scan()
                guard !Task.isCancelled, space.link === link else { return }
                rows = items
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

private struct DesktopDetail: View {
    let space: RemoteWorkspace
    let client: DesktopCandidates
    @Binding var submitting: Bool
    let finish: () -> Void
    @State var offer: DesktopOffer
    @Environment(\.scenePhase) private var phase
    @State private var deadline: ContinuousClock.Instant?
    @State private var issue: String?
    @State private var reading = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AgentIcon(tool: offer.entry.tool, size: 34)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: offer.entry.label).font(.headline)
                        Text(verbatim: offer.entry.cwd).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    }
                }
                if !offer.entry.displayPreview.isEmpty {
                    Text(verbatim: offer.entry.displayPreview).lineLimit(5).foregroundStyle(.secondary)
                }
                if !offer.entry.conversation.isEmpty {
                    Button("只读预览", systemImage: "text.bubble") { reading = true }.disabled(submitting)
                }
            }
            Section {
                Text(offer.mode.hint)
                if let issue { Text(verbatim: issue).foregroundStyle(.red) }
                if offer.mode != .view {
                    Button(action: submit) {
                        HStack {
                            if submitting || deadline != nil { ProgressView().controlSize(.small) }
                            if deadline != nil { Text("取消等待") }
                            else { Text(offer.mode.label) }
                        }.frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(submitting || space.link !== client.link)
                }
            }
        }
        .navigationTitle("桌面会话").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(submitting)
        .navigationDestination(isPresented: $reading) {
            DesktopPreview(entry: offer.entry, client: client)
        }
        .task(id: phase == .active && !reading ? deadline : nil) {
            guard let deadline, phase == .active, !reading else { return }
            do {
                while ContinuousClock.now < deadline {
                    guard space.link === client.link else { throw LinkError.offline }
                    let result = try await client.request(offer, claim: false)
                    guard !Task.isCancelled, self.deadline == deadline, space.link === client.link else { return }
                    if case let .changed(next) = result, next.mode != .wait {
                        offer = next
                        self.deadline = nil
                        return
                    }
                    try await Task.sleep(for: .seconds(3))
                }
                throw LinkError.rejected(NSLocalizedString("等待已超过 5 分钟，请重新检查。", comment: ""))
            } catch {
                guard !Task.isCancelled, self.deadline == deadline else { return }
                issue = error.localizedDescription
                self.deadline = nil
            }
        }
    }

    private func submit() {
        guard !submitting, space.link === client.link else { return }
        issue = nil
        if offer.mode == .wait {
            deadline = deadline == nil ? ContinuousClock.now.advanced(by: .seconds(300)) : nil
            return
        }
        submitting = true
        Task {
            defer { submitting = false }
            do {
                let result = try await client.request(offer, claim: true)
                guard space.link === client.link else { throw LinkError.offline }
                switch result {
                case .changed(let updated): offer = updated
                case .opened(let row):
                    try space.activate(row)
                    finish()
                }
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct DesktopPreview: View {
    let entry: RemoteEntry
    let client: DesktopCandidates
    @State private var page = DesktopTranscript()
    @State private var loading = true
    @State private var issue: String?
    @State private var revision = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let issue { Text(verbatim: issue).foregroundStyle(.red) }
                if loading { ProgressView().frame(maxWidth: .infinity) }
                else if page.more || issue != nil {
                    Button(issue == nil ? NSLocalizedString("加载更早的消息", comment: "") : NSLocalizedString("重试", comment: "")) {
                        revision += 1
                    }
                } else if page.lines.isEmpty {
                    ContentUnavailableView("暂无文字消息", systemImage: "text.bubble")
                }
                ForEach(page.lines) { line in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: line.user ? NSLocalizedString("我", comment: "") : entry.tool)
                            .font(.caption.bold()).foregroundStyle(SidekickStyle.accent)
                        Text(verbatim: line.text).lineSpacing(4).textSelection(.enabled)
                    }
                }
            }.frame(maxWidth: SidekickStyle.readingWidth).padding()
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .navigationTitle("只读预览").navigationBarTitleDisplayMode(.inline)
        .task(id: revision) {
            loading = true
            issue = nil
            defer { loading = false }
            do {
                let fields = try page.request(for: entry)
                let response = try await client.link.call("get_messages", fields, "messages")
                try Task.checkCancellation()
                try page.apply(response, conversation: entry.conversation)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
