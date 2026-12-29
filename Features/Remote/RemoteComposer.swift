import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

private struct PastedPicture: Transferable {
    let data: Data
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { data in
            guard data.count <= PreviewFile.uploadLimit else { throw PreviewFile.Failure.size }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(source), let ext = UTType(type as String)?.preferredFilenameExtension
            else { throw PreviewFile.Failure.name }
            return PastedPicture(data: data, name: "Pasted." + ext)
        }
    }
}

struct TranscriptHeader: View {
    let chat: RemoteChat
    @Environment(PreviewRouter.self) private var previews

    private func description(_ context: HandoverReceipt.Context) -> LocalizedStringKey {
        switch context {
        case .notRequested: "已交接，未请求上下文"
        case .empty: "已交接，没有可用的上下文"
        case .included: "已交接，包含最近的上下文"
        }
    }

    var body: some View {
        if let receipt = chat.handover {
            Button {
                previews.show(NSLocalizedString("交接原文", comment: "")) {
                    SelectableSource(text: receipt.prompt)
                }
            } label: {
                Label(description(receipt.context), systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline).frame(minHeight: 44)
            }
        }
        if chat.entry.terminal {
            ScrollView(.horizontal) {
                Text(verbatim: chat.screen).font(.caption.monospaced()).textSelection(.enabled)
                    .padding(14).foregroundStyle(.white)
            }.background(SidekickStyle.editor, in: .rect(cornerRadius: 12))
        } else if chat.loading {
            ProgressView().frame(maxWidth: .infinity)
        } else if chat.timeline.hasMore {
            Button("加载更早的消息") { Task { await chat.history(earlier: true) } }
                .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
        } else if chat.connected && chat.timeline.messages.isEmpty && !chat.running {
            Text(chat.entry.cwd).font(.footnote.monospaced()).foregroundStyle(.secondary)
        }
    }
}

struct StreamingReply: View {
    let chat: RemoteChat
    var avatar: AgentIdentity? = nil
    var phase: String = "working"
    var controller: AgentAvatarController? = nil

    var body: some View {
        let value = chat.timeline.streaming
        if chat.connected && chat.running && !chat.closed {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    AgentIconOrAvatar(tool: chat.entry.tool, identity: avatar, iconSize: 24, avatarSize: 26,
                                      phase: phase, controller: controller, mirror: true)
                    Text(verbatim: avatar?.name ?? (chat.options.modelID.isEmpty ? chat.entry.tool : chat.options.modelTitle))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    ProgressView().controlSize(.small)
                    Text(value.string("status").isEmpty ? NSLocalizedString("处理中", comment: "") : value.string("status"))
                        .lineLimit(2).truncationMode(.tail)
                }.font(.footnote).foregroundStyle(.secondary)
                if value.flag("active") {
                    if !value.string("thinking").isEmpty {
                        DisclosureGroup("思考") { Text(verbatim: value.string("thinking")) }
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ReplyProse(source: value.string("text"))
                }
            }
        }
    }
}

struct ChatMenu: View {
    let chat: RemoteChat
    let space: RemoteWorkspace
    var avatarController: AgentAvatarController? = nil
    @State private var confirmation: String?
    @State private var stopping = false
    @State private var switching = false
    @State private var desktop = false
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        Menu("会话操作", systemImage: "ellipsis") {
            if space.capabilities.contains("desktop_preview_v5") {
                Button("远程桌面", systemImage: "display") { desktop = true }
                    .disabled(!chat.connected)
                    .accessibilityIdentifier("openDesktop")
            }
            if chat.canWrite {
                if !chat.entry.terminal && !chat.entry.isDesktop {
                    if width == .regular && space.supportsPTY && chat.sharedPTY == nil {
                        Menu("并排终端", systemImage: "rectangle.split.2x1") {
                            Button("新建独立 Shell", systemImage: "plus") {
                                chat.perform { try await space.start(tool: "shell", cwd: chat.entry.cwd, terminal: true, beside: chat) }
                            }.disabled(chat.busy || chat.entry.cwd.isEmpty)
                            ForEach(space.terminals) { item in
                                Button(item.label) { space.showTerminal(item) }
                            }
                        }
                    }
                    Button("模型与权限", systemImage: "slider.horizontal.3") { chat.panel = .config }
                    Button("交接会话", systemImage: "arrow.right.arrow.left") { chat.panel = .handover }
                    Button("压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left") { chat.panel = .compact }
                }
                if supportsModeSwitch {
                    Button(chat.entry.terminal || chat.sharedPTY != nil ? NSLocalizedString("切回对话", comment: "") : NSLocalizedString("切到终端", comment: ""), systemImage: "terminal") {
                        if chat.supportsSharedTerminal { chat.perform { try await space.switchMode(chat) } }
                        else { switching = true }
                    }
                        .disabled(chat.busy || (!chat.supportsSharedTerminal && (chat.running || chat.inputBlocked)))
                        .accessibilityIdentifier("switchSessionMode")
                }
                Button("工作区改动", systemImage: "point.3.connected.trianglepath.dotted") { chat.panel = .context }
            }
            if chat.pty == nil {
                Button("附件与传输", systemImage: "paperclip") { chat.panel = .transfers }
                    .accessibilityIdentifier("openTransfers")
            }
            if let library = space.account.library, !chat.timeline.messages.isEmpty {
                Button("保存离线副本", systemImage: "tray.and.arrow.down") {
                    do {
                        try library.save(chat.timeline.messages, id: space.storageKey(chat.entry, forCopy: true),
                                         title: space.displayTitle(chat.entry), station: space.station.name, tool: chat.entry.tool)
                        let count = chat.timeline.messages.count
                        confirmation = count == 1
                            ? NSLocalizedString("已在本机保存 1 条消息，不含附件文件。可在工作站页查看。", comment: "")
                            : String(format: NSLocalizedString("已在本机保存 %1$@ 条消息，不含附件文件。可在工作站页查看。", comment: ""), "\(count)")
                    } catch { confirmation = error.localizedDescription }
                }
            }
            if !chat.conversation.isEmpty && !chat.entry.isDesktop {
                Button("复制对话 ID", systemImage: "doc.on.doc") { UIPasteboard.general.string = chat.conversation }
                Button("关联会话", systemImage: "list.bullet.indent") { chat.panel = .related }
                    .disabled(!chat.connected)
                if chat.entry.relation != 1 && chat.entry.tool.lowercased() == "codex" {
                    Button("新建分支", systemImage: "arrow.triangle.branch") {
                        chat.perform { try await space.start(tool: chat.entry.tool, cwd: chat.entry.cwd,
                                                             resume: chat.conversation, fork: true) }
                    }.disabled(space.link == nil || chat.busy || chat.running || !chat.requests.isEmpty)
                }
            }
            if chat.canWrite {
                if chat.running && !chat.entry.terminal {
                    Button("停止生成", systemImage: "stop.fill") {
                        avatarController?.dialogue.clear()
                        chat.perform { _ = try await chat.link.call("interrupt_turn", chat.base) }
                    }
                }
                Button(stopLabel, systemImage: chat.entry.isDesktop ? "xmark.circle" : "stop.circle",
                       role: .destructive) { stopping = true }
                    .disabled(chat.busy)
                    .accessibilityIdentifier(chat.entry.isDesktop ? "detachDesktop" : "stopSession")
            }
        }
        .accessibilityIdentifier("chatMenu")
        .fullScreenCover(isPresented: $desktop) { DesktopView(chat: chat) }
        .alert("离线副本", isPresented: Binding(get: { confirmation != nil },
               set: { if !$0 { confirmation = nil } })) {
            Button("好") { confirmation = nil }
        } message: { Text(confirmation ?? "") }
        .confirmationDialog("切换会重启工作站上的工具进程，继续吗？", isPresented: $switching, titleVisibility: .visible) {
            Button("确认切换") { chat.perform { try await space.switchMode(chat) } }
        }
        .confirmationDialog(stopQuestion, isPresented: $stopping, titleVisibility: .visible) {
            Button(stopLabel, role: .destructive) {
                chat.perform { await space.stop(chat.entry) }
            }
            .accessibilityIdentifier(chat.entry.isDesktop ? "confirmDetachDesktop" : "confirmStopSession")
        }
    }

    private var supportsModeSwitch: Bool {
        guard !chat.entry.isDesktop else { return false }
        if chat.entry.terminal {
            guard let tool = chat.entry.returnTool else { return false }
            return space.capabilities.contains(tool == "pi" ? "pi_terminal_return_v1" : "terminal_return_v1")
        }
        return space.supportsPTY && space.sideTerminal == nil
    }

    private var stopLabel: String {
        chat.entry.isDesktop ? NSLocalizedString("解除接管", comment: "") : NSLocalizedString("结束会话", comment: "")
    }

    private var stopQuestion: String {
        chat.entry.isDesktop ? NSLocalizedString("解除桌面接管？电脑上的原终端将继续运行。", comment: "")
            : NSLocalizedString("结束工作站上的会话？", comment: "")
    }
}

struct RemoteComposer: View {
    @Environment(PreviewRouter.self) private var previews
    @Bindable var chat: RemoteChat
    let space: RemoteWorkspace
    let editing: FocusState<Bool>.Binding
    var avatarController: AgentAvatarController? = nil
    let following: Bool
    let latest: () -> Void
    let jump: (String) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var importing = false
    @State private var photos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var selection: AttachmentSelection?
    @State private var textSelection: TextSelection?
    @State private var cursor: Int?
    @State private var compactReady = false
    @State private var compactDismissed = false
    @State private var pasteAvailable = false
    @State private var pastedImage = false
    @State private var seenPaste = -1

    private var token: ComposerToken? {
        guard editing.wrappedValue, chat.canWrite, !chat.entry.terminal else { return nil }
        return ComposerToken(chat.draft, cursor: cursor)
    }

    private var presentation: ComposerPresentation {
        ComposerPresentation(
            active: phase == .active && chat.canWrite && !chat.entry.terminal && !chat.dialog.flag("open") &&
                !importing && !photos && selection == nil && chat.panel == nil && !previews.isPresenting && chat.error == nil,
            following: following, suggestions: token != nil, hasContext: chat.message.hasContext,
            hasRequest: !chat.requests.isEmpty, transferring: chat.progress != nil,
            pasteAvailable: pasteAvailable && editing.wrappedValue && chat.draft.isEmpty,
            running: chat.running || chat.busy, usage: chat.options.contextPercent, dismissed: compactDismissed)
    }

    private func updatePaste() {
        guard phase == .active, editing.wrappedValue, chat.draft.isEmpty, !chat.message.hasContext else {
            pasteAvailable = false
            return
        }
        let board = UIPasteboard.general
        pastedImage = board.hasImages
        pasteAvailable = seenPaste != board.changeCount && (pastedImage || board.hasStrings)
    }

    private func dismissPaste() {
        seenPaste = UIPasteboard.general.changeCount
        pasteAvailable = false
    }

    @ViewBuilder private var floating: some View {
        switch presentation.overlay {
        case .suggestions:
            if let token {
                ComposerSuggestions(chat: chat, space: space, token: token) { value, reference in
                    guard self.token == token else { return }
                    if let reference {
                        guard chat.message.references.count < 3, !chat.message.references.contains(where: { $0.id == reference.id }) else { return }
                        chat.message.references.append(reference)
                    }
                    chat.draft = value
                    let pos = value.index(value.endIndex, offsetBy: -token.trailing.count)
                    textSelection = TextSelection(insertionPoint: pos)
                    cursor = pos.utf16Offset(in: value)
                }
                .id(token.query)
            }
        case .latest:
            Button("回到最新", systemImage: "arrow.down", action: latest)
                .labelStyle(.iconOnly).buttonStyle(MessageButtonStyle())
                .foregroundStyle(SidekickStyle.accent)
                .modifier(ComposerHintSurface(singleButton: true))
                .accessibilityShowsLargeContentViewer()
                .accessibilityIdentifier("jumpToLatest")
        case .compact:
            if compactReady, let percent = chat.options.contextPercent {
                let usage = String(format: NSLocalizedString("上下文已用 %1$@%%", comment: ""), "\(percent)")
                HStack(spacing: 0) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .foregroundStyle(SidekickStyle.accent).accessibilityHidden(true)
                            Text(verbatim: usage).monospacedDigit()
                            compactButton
                        }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: usage).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                            compactButton
                        }.padding(.top, 10)
                    }
                    closeHint { compactDismissed = true }
                }
                .font(.subheadline)
                .padding(.leading, 14)
                .modifier(ComposerHintSurface())
                .accessibilityIdentifier("compactHint")
            }
        case .paste:
            HStack(spacing: 6) {
                if pastedImage {
                    PasteButton(payloadType: PastedPicture.self) { images in
                        dismissPaste()
                        guard let image = images.first, chat.canWrite else { return }
                        do {
                            let file = try PreviewFile(data: image.data, name: image.name)
                            selection = AttachmentSelection(prepared: [file])
                        } catch { chat.error = error.localizedDescription }
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("粘贴图片")
                    Text("粘贴图片").font(.subheadline).accessibilityHidden(true)
                } else {
                    PasteButton(payloadType: String.self) { items in
                        dismissPaste()
                        chat.draft.append(items.joined(separator: "\n"))
                    }
                }
                closeHint { dismissPaste() }
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .modifier(ComposerHintSurface())
            .accessibilityIdentifier("pasteHint")
        case .none: EmptyView()
        }
    }

    private var compactButton: some View {
        Button { chat.panel = .compact } label: {
            Text("压缩").fontWeight(.semibold)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(SidekickStyle.accent)
    }

    private func closeHint(_ action: @escaping () -> Void) -> some View {
        Button("关闭", systemImage: "xmark", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(MessageButtonStyle(size: 12))
            .foregroundStyle(.secondary)
            .accessibilityShowsLargeContentViewer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let issue = chat.storageError {
                Text(String(format: NSLocalizedString("草稿存储异常 · %@", comment: ""), issue)).font(.footnote).foregroundStyle(.red)
            }
            if let error = chat.error, chat.panel == nil, chat.inspectedRequest == nil {
                HStack {
                    Text(error).font(.footnote).foregroundStyle(.red)
                    Spacer()
                    Button("关闭", systemImage: "xmark") { chat.error = nil }
                        .labelStyle(.iconOnly).buttonStyle(MessageButtonStyle(size: 13))
                }
            }
            if chat.entry.tool == "docklet-ui" { EmptyView() }
            else if !chat.canWrite || space.link == nil {
                status
            } else {
                if chat.entry.terminal || chat.dialog.flag("open") { keys }
                input
                    .overlay(alignment: .top) {
                        floating
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                            .alignmentGuide(.top) { $0[.bottom] }
                    }
            }
        }
        .task(id: presentation.overlay) {
            compactReady = false
            if presentation.overlay == .compact {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                if !Task.isCancelled && presentation.overlay == .compact { compactReady = true }
            } else if presentation.overlay == .paste {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                if !Task.isCancelled && presentation.overlay == .paste { dismissPaste() }
            }
        }
        .onChange(of: editing.wrappedValue) { _, _ in updatePaste() }
        .onChange(of: chat.message.hasContext) { _, _ in updatePaste() }
        .onChange(of: phase) { _, _ in updatePaste() }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in updatePaste() }
        .onChange(of: chat.draft) { _, text in
            if let textSelection, case .selection(let range) = textSelection.indices, range.isEmpty,
               range.lowerBound <= text.endIndex {
                cursor = range.lowerBound.utf16Offset(in: text)
            } else { cursor = nil }
            if pasteAvailable && !text.isEmpty { dismissPaste() }
        }
        .onChange(of: textSelection) { _, value in
            if let value, case .selection(let range) = value.indices, range.isEmpty, range.lowerBound <= chat.draft.endIndex {
                cursor = range.lowerBound.utf16Offset(in: chat.draft)
            } else { cursor = nil }
        }
        .onChange(of: chat.conversation) { _, _ in compactDismissed = false }
        .sensoryFeedback(.success, trigger: chat.receipt?.id) { _, new in new != nil }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: SidekickStyle.readingWidth).frame(maxWidth: .infinity)
        .background(SidekickStyle.paper)
        .sheet(item: $chat.panel) { panel in
            ChatTools(panel: panel, chat: chat, space: space)
                .presentationDragIndicator(panel == .request ? .visible : .automatic)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard chat.canWrite, !chat.busy, !urls.isEmpty, urls.count <= 6, urls.allSatisfy(\.isFileURL) else { return false }
            selection = AttachmentSelection(files: urls)
            return true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do {
                let urls = try result.get()
                guard !urls.isEmpty else { return }
                guard urls.count <= 6 else { throw LinkError.rejected(NSLocalizedString("一次最多选择 6 个附件，请分批添加。", comment: "")) }
                selection = AttachmentSelection(files: urls)
            } catch { chat.error = error.localizedDescription }
        }
        .photosPicker(isPresented: $photos, selection: $pickedPhotos, maxSelectionCount: 6,
                      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            selection = AttachmentSelection(photos: items)
            pickedPhotos = []
        }
        .sheet(item: $selection) { items in
            AttachmentReview(chat: chat, selection: items)
        }
        .onChange(of: chat.canWrite) { _, active in
            if !active { selection = nil }
        }
    }

    private var status: some View {
        VStack(spacing: 6) {
            if chat.closed {
                Label("会话已结束", systemImage: "stop.circle")
                    .foregroundStyle(.secondary)
            } else if space.link == nil {
                HStack(spacing: 10) {
                    if space.busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "wifi.slash").foregroundStyle(.secondary)
                    }
                    Text("连接已断开").foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("重新连接", systemImage: "arrow.clockwise") { Task { await space.reconnect() } }
                        .disabled(space.busy).buttonStyle(.bordered)
                        .accessibilityIdentifier("reconnectChat")
                }
                if let error = space.error, error != LinkError.offline.localizedDescription {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            } else if !chat.connected {
                if chat.error == nil {
                    ProgressView()
                } else {
                    Button("重试订阅", systemImage: "arrow.clockwise") { Task { await chat.load(chat.link) } }
                        .buttonStyle(.bordered)
                }
            } else if chat.entry.relation == 1 || (!chat.entry.resumable && chat.entry.liveID.isEmpty) {
                let label = chat.entry.relation == 1 ? NSLocalizedString("子任务 · 只读", comment: "")
                    : NSLocalizedString("历史记录 · 只读", comment: "")
                Label(label, systemImage: "eye").foregroundStyle(.secondary)
            } else {
                Button("继续这段对话", systemImage: "arrow.turn.up.right") {
                    chat.perform { try await space.resume(chat.entry) }
                }.disabled(chat.busy).buttonStyle(.borderedProminent)
            }
        }
        .font(.subheadline.weight(.medium))
        .controlSize(.large)
        .frame(maxWidth: .infinity, minHeight: 48)
    }

    @ViewBuilder private var transferProgress: some View {
        if let item = chat.progress {
            HStack(spacing: 10) {
                Image(systemName: item.uploading ? "arrow.up" : "arrow.down").font(.footnote)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.cancelled ? NSLocalizedString("正在取消…", comment: "") : item.name).lineLimit(1).truncationMode(.middle)
                    if item.total > 0 {
                        ProgressView(value: Double(item.completed), total: Double(item.total))
                    }
                }
                if item.total > 0 {
                    Text("\(100 * item.completed / item.total)%").monospacedDigit()
                }
                if !item.committing {
                    Button("取消传输", systemImage: "xmark") { chat.cancelTransfer() }
                        .buttonStyle(MessageButtonStyle(size: 14)).labelStyle(.iconOnly).disabled(item.cancelled)
                }
            }.font(.footnote).padding(.horizontal, 12)
        }
    }

    private var modelButton: some View {
        let options = chat.options
        let window = QuotaWindow.current(space.quota(for: chat), model: options.modelID, name: options.modelTitle)
            .max { $0.used < $1.used }
        let level = chat.config.string("thinking_level")
        let usage = [options.contextPercent.map { String(format: NSLocalizedString("上下文已用 %1$@%%", comment: ""), "\($0)") },
                     window.map { String(format: NSLocalizedString("%1$@ 剩余 %2$@%%", comment: ""), "\($0.label)", "\(100 - $0.used)") }].compactMap { $0 }.joined(separator: "，")
        let elevated = (2...4).contains(chat.config.number("runtime_mode"))
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            chat.panel = .config
        } label: {
            ZStack {
                if let percent = options.contextPercent {
                    let tint: Color = percent >= 85 ? .red : percent >= 60 ? .orange : SidekickStyle.accent
                    Circle().stroke(Color.secondary.opacity(0.18), lineWidth: 2).padding(2)
                    if percent > 0 {
                        Circle().trim(from: 0, to: CGFloat(percent) / 100)
                            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90)).padding(2)
                    }
                }
                AgentIcon(tool: chat.entry.tool, size: 20)
            }
            .frame(width: 36, height: 36)
            .overlay(alignment: .bottomTrailing) {
                if elevated {
                    Circle().fill(.purple).frame(width: 7, height: 7)
                        .padding(2).background(SidekickStyle.surface, in: Circle())
                }
            }
        }
        .buttonStyle(ComposerModelButtonStyle())
        .accessibilityLabel(Text(verbatim: String(format: NSLocalizedString("模型与思考设置 · %@", comment: ""), options.modelTitle +
                                 (level.isEmpty ? "" : " · " + ReasoningScale.label(level)))))
        .accessibilityValue(Text(verbatim: ListFormatter.localizedString(byJoining: [chat.entry.tool, usage, elevated ? NSLocalizedString("非默认权限", comment: "") : ""].filter { !$0.isEmpty })))
        .accessibilityIdentifier("modelSettings")
    }

    private var input: some View {
        let expanded = editing.wrappedValue || !chat.draft.isEmpty || chat.message.hasContext ||
            selection != nil || chat.progress?.uploading == true
        return VStack(spacing: 4) {
            if chat.progress != nil || chat.message.hasContext { DraftStrip(chat: chat, jump: jump) { transferProgress } }
            composerRows(expanded: expanded)
        }
        .padding(8)
        .modifier(ComposerSurface(focused: editing.wrappedValue))
    }

    private func composerRows(expanded: Bool) -> some View {
        ComposerRows(expanded: expanded) {
            attachmentMenu
        } field: {
            TextField(chat.entry.terminal ? NSLocalizedString("输入终端指令", comment: "") :
                        NSLocalizedString("发消息，用 @ 引用文件或会话", comment: ""), text: $chat.draft, selection: $textSelection, axis: .vertical)
                .textInputAutocapitalization(chat.entry.terminal ? .never : .sentences)
                .focused(editing).lineLimit(1...(expanded ? 6 : 1)).autocorrectionDisabled()
                .accessibilityIdentifier("remoteDraft")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { editing.wrappedValue = true }
                .onChange(of: chat.draft) { oldValue, newValue in
                    guard !chat.entry.terminal, editing.wrappedValue else { return }
                    avatarController?.onType(delta: newValue.count - oldValue.count, text: newValue, cursor: newValue.count)
                }
        } tools: {
            if chat.entry.terminal {
                Text("终端").font(.footnote).foregroundStyle(.secondary)
            } else if !chat.config.isEmpty {
                modelButton
                modelLabel
            }
        } trailing: {
            if chat.queuedCount > 0 {
                Label(String(chat.queuedCount), systemImage: "clock")
                    .font(.caption.monospacedDigit()).accessibilityIdentifier("queuedInput")
            }
            sendButton
        }
    }

    private var modelLabel: some View {
        Button { chat.panel = .config } label: {
            HStack(spacing: 5) {
                Text(verbatim: chat.options.modelTitle)
                    .font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                let level = chat.config.string("thinking_level")
                if !level.isEmpty {
                    Text(verbatim: ReasoningScale.label(level))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHidden(true)
    }

    private var attachmentMenu: some View {
        Menu {
            if !chat.unsent.isEmpty {
                Menu("切换未发送草稿", systemImage: "tray.full") {
                    ForEach(chat.unsent.indices, id: \.self) { i in
                        Button { chat.swapUnsent(at: i) } label: {
                            Text(verbatim: String(chat.unsent[i].payload.prefix(60))).lineLimit(2)
                        }
                    }
                }
                .disabled(chat.busy)
            }
            Button("选择照片", systemImage: "photo") { photos = true }
            Button("选择文件", systemImage: "paperclip") { importing = true }
            Button("引用工作区文件", systemImage: "at") { chat.panel = .files }
            Button("命令", systemImage: "slash.circle") { chat.panel = .commands }
            Button("旁白追问", systemImage: "bubble.left") { chat.panel = .btw }
        } label: {
            Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                .frame(width: 36, height: 36).background(.primary.opacity(0.06), in: Circle())
                .frame(width: 44, height: 44)
        }.accessibilityLabel("添加内容").disabled(chat.busy)
    }

    @ViewBuilder private var sendButton: some View {
        let ready = !chat.inputBlocked && chat.message.hasContent
        let running = chat.running && !chat.entry.terminal
        if chat.busy {
            ProgressView().frame(width: 44, height: 44)
        } else {
            HStack(spacing: 0) {
                if running {
                    Button("停止生成", systemImage: "stop.fill") {
                        avatarController?.dialogue.clear()
                        chat.perform { _ = try await chat.link.call("interrupt_turn", chat.base) }
                    }
                    .labelStyle(.iconOnly).buttonStyle(MessageButtonStyle())
                    .accessibilityIdentifier("remoteStop")
                }
                if ready && chat.canQueue {
                    QueueSendButton(steer: chat.config.flag("supports_steer"), send: send)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("remoteSend")
                } else if ready || !running {
                    ComposerSendButton(ready: ready) { send(false) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("remoteSend")
                }
            }
            .fixedSize().layoutPriority(1)
        }
    }

    private func send(_ queue: Bool) {
        guard chat.canWrite, !chat.inputBlocked, !chat.busy, !queue || chat.canQueue,
              chat.message.hasContent else { return }
        var accepted: (@MainActor () -> Void)?
        if !chat.entry.terminal {
            editing.wrappedValue = false
            avatarController?.onSend()
            accepted = avatarController?.dialogue.onReceipt(text: chat.message.text, after: chat.timeline.latestSequence)
        }
        chat.send(queue: queue, accepted: accepted)
    }

    private var keys: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach([2, 3, 4, 5, 6, 7, 8, 9, 1, 10, 11], id: \.self) { key in
                    Button(["", "↵", "Esc", "Tab", "⇤", "⌫", "↑", "↓", "←", "→", "⌃C", "⌃D"][key]) { chat.key(key) }
                        .buttonStyle(MessageButtonStyle()).disabled(chat.busy)
                }
            }
        }.scrollIndicators(.hidden)
    }
}

/// 提示悬在输入区上方。只有独立按钮响应整块玻璃的按压，组合提示各自响应操作。
private struct ComposerHintSurface: ViewModifier {
    var singleButton = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let hint = content.padding(2)
        if reduceTransparency || contrast == .increased {
            hint.background {
                shape.fill(SidekickStyle.surface)
                    .overlay { shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.18)) }
            }
        } else {
            hint.glassEffect(singleButton && !reduceMotion ? .regular.interactive() : .regular, in: shape)
        }
    }
}

private struct ComposerModelButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .frame(width: 48, height: 48)
            .background(.primary.opacity(configuration.isPressed ? 0.07 : 0), in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}
