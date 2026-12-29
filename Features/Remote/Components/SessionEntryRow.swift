import SwiftUI

struct SessionEntryRow: View {
    let entry: RemoteEntry
    let title: String
    var source: String?
    var activity = 0
    var selected = false
    var relatedCount = 0
    var avatar: AgentIdentity? = nil
    var avatarPhase: String = "idle"
    var openRelated: (() -> Void)?
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var history: Bool { entry.sessionID.isEmpty }
    private var hasRelated: Bool { relatedCount > 0 && openRelated != nil }
    private var portraitPhase: String { history ? "still" : avatarPhase }
    private var status: SessionStatus? {
        if avatarPhase == "dispatch" { return .offline }
        return switch activity {
        case 2: .working
        case 3: .approval
        case 4: .question
        case 5: .failed
        default: nil
        }
    }

    private var kind: (icon: String, title: String)? {
        if entry.isDesktop { return ("desktopcomputer", NSLocalizedString("已接管桌面会话", comment: "")) }
        if entry.terminal { return ("terminal", NSLocalizedString("终端", comment: "")) }
        guard entry.sourceKey != nil else { return nil }
        if entry.relation == 1 { return ("list.bullet.indent", NSLocalizedString("子任务", comment: "")) }
        return ("arrow.triangle.branch", NSLocalizedString("分支", comment: ""))
    }

    var body: some View {
        let detail = detailLine
        let time = history ? entry.historyTime() : ""
        let timeBesideCount = hasRelated && !textSize.isAccessibilitySize
        let taskSummary = entry.tasks.isEmpty ? nil : SessionTaskCount.summary(entry.tasks)
        let spoken = sessionDescription(title, [avatar?.name, entry.tool, status?.title, kind?.title, detail.text,
                                                 taskSummary, timeBesideCount ? nil : time])
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Button(action: open) {
                HStack(alignment: textSize.isAccessibilitySize ? .top : .center, spacing: 10) {
                    AgentIconOrAvatar(tool: entry.tool, identity: avatar, iconSize: 25, avatarSize: 42,
                                      phase: portraitPhase, badge: status == nil)
                        .frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        titleLine(time)
                        summary(detail)
                        if textSize.isAccessibilitySize {
                            if !entry.tasks.isEmpty { SessionTaskCount(tasks: entry.tasks) }
                            if !time.isEmpty { timestamp(time) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: spoken))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("open-" + entry.id)
            if hasRelated, let openRelated {
                Button(action: openRelated) {
                    metadata(timeBesideCount ? time : "")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: NSLocalizedString("查看 %1$@ 条关联会话", comment: ""), "\(relatedCount)"))
                .accessibilityValue(Text(verbatim: timeBesideCount ? time : ""))
                .accessibilityIdentifier("related-" + entry.id)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(selected ? SidekickStyle.prompt : Color.clear, in: .rect(cornerRadius: 14))
    }

    private var detailLine: (text: String, folder: Bool) {
        let detail = entry.historyDetail(title: title, source: source)
        if detail.text.localizedCaseInsensitiveCompare(title) != .orderedSame { return detail }
        return (NSLocalizedString("暂无消息预览", comment: ""), false)
    }

    private func titleLine(_ time: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: title)
                .font(.body.weight(selected ? .semibold : .medium))
                .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                .foregroundStyle(.primary)
            if let kind {
                Image(systemName: kind.icon)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(entry.isDesktop ? SidekickStyle.accent : Color.secondary)
                    .fixedSize()
            }
            // 活动伙伴自带角标。静态历史头像或工具图标才需要额外的状态符号。
            if let status, avatar == nil || CabinSprites.symbol(portraitPhase) == nil {
                status.mark
            }
            if !textSize.isAccessibilitySize && !hasRelated && !time.isEmpty {
                Spacer(minLength: 0)
                timestamp(time)
            }
        }
    }

    private func summary(_ detail: (text: String, folder: Bool)) -> some View {
        let name = avatar?.name ?? ""
        let showName = !history && !name.isEmpty && ![entry.tool, title, detail.text].contains {
            $0.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        return HStack(spacing: 5) {
            if detail.folder { Image(systemName: "folder").font(.footnote) }
            if showName {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: name + " · " + detail.text)
                    Text(verbatim: detail.text)
                }
            } else {
                Text(verbatim: detail.text)
            }
            if !textSize.isAccessibilitySize && !entry.tasks.isEmpty {
                Spacer(minLength: 0)
                SessionTaskCount(tasks: entry.tasks).layoutPriority(1)
            }
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
        .truncationMode(detail.folder ? .middle : .tail)
    }

    private func timestamp(_ time: String) -> some View {
        Text(verbatim: time).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(1).fixedSize()
    }

    private func metadata(_ time: String) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            if !time.isEmpty { timestamp(time) }
            Label(String(relatedCount), systemImage: "square.3.layers.3d")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.medium)).monospacedDigit()
                .foregroundStyle(SidekickStyle.accent)
        }
        .padding(.leading, textSize.isAccessibilitySize ? 56 : 0)
        .frame(minWidth: 48, minHeight: 48, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false).contentShape(Rectangle())
    }
}

struct SessionTaskCount: View {
    let tasks: [SessionTask]
    var compact = false

    static func summary(_ tasks: [SessionTask]) -> String {
        String(format: NSLocalizedString("子任务 %1$@ 项，%2$@ 项执行中", comment: ""),
               String(tasks.count), String(tasks.filter(\.active).count))
    }

    var body: some View {
        let running = tasks.filter(\.active).count
        let tint = running > 0 ? SidekickStyle.accent : Color.secondary
        HStack(spacing: 4) {
            Image(systemName: "list.bullet.indent")
            if !compact {
                Text(verbatim: running > 0 ? "\(running)/\(tasks.count)" : String(tasks.count))
                    .monospacedDigit()
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.summary(tasks)))
    }
}

enum SessionStatus {
    case working, thinking, approval, question, failed, offline, closed

    var title: String {
        switch self {
        case .working: NSLocalizedString("生成中", comment: "")
        case .thinking: NSLocalizedString("思考中", comment: "")
        case .approval: NSLocalizedString("待审批", comment: "")
        case .question: NSLocalizedString("待回答", comment: "")
        case .failed: NSLocalizedString("会话异常", comment: "")
        case .offline: NSLocalizedString("连接已断开", comment: "")
        case .closed: NSLocalizedString("会话已结束", comment: "")
        }
    }

    var tint: Color {
        switch self {
        case .approval, .question: SidekickStyle.approval
        case .working, .thinking: SidekickStyle.accent
        case .failed: .red
        case .offline, .closed: .secondary
        }
    }

    var mark: some View {
        Group {
            switch self {
            case .working, .thinking: ProgressView().controlSize(.mini)
            case .approval: Image(systemName: "hand.raised.fill")
            case .question: Image(systemName: "questionmark.bubble.fill")
            case .failed: Image(systemName: "exclamationmark.circle.fill")
            case .offline: Image(systemName: "wifi.slash")
            case .closed: Image(systemName: "stop.circle")
            }
        }
        .font(.caption).foregroundStyle(tint).fixedSize()
    }
}

/// 折叠视图仍朗读完整内容，昵称与工具或会话同名时只读一次。
func sessionDescription(_ title: String, _ fields: [String?]) -> String {
    var seen: Set<String> = [title.lowercased()]
    return fields.compactMap { value -> String? in
        guard let value, !value.isEmpty, seen.insert(value.lowercased()).inserted else { return nil }
        return value
    }.joined(separator: " · ")
}
