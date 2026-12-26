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
    @ScaledMetric(relativeTo: .headline) private var titleHeight: CGFloat = 21
    @ScaledMetric(relativeTo: .subheadline) private var detailHeight: CGFloat = 18

    var body: some View {
        let detail = entry.historyDetail(title: title, source: source)
        let time = entry.sessionID.isEmpty ? entry.historyTime() : ""
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 10) {
                    AgentIconOrAvatar(tool: entry.tool, identity: avatar, iconSize: 24, avatarSize: 36,
                                      phase: entry.sessionID.isEmpty ? "still" : avatarPhase, badge: true)
                        .frame(width: 36, height: 36)
                        .background(avatar == nil ? SidekickStyle.accent.opacity(0.065) : Color.clear,
                                    in: .rect(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(verbatim: title).font(.headline)
                            if entry.isDesktop {
                                Image(systemName: "desktopcomputer").font(.caption)
                                    .foregroundStyle(SidekickStyle.accent).accessibilityLabel("已接管桌面会话")
                            } else if entry.terminal || entry.sourceKey != nil {
                                Image(systemName: symbol).font(.caption).foregroundStyle(.secondary)
                                    .accessibilityLabel(entry.terminal ? NSLocalizedString("终端", comment: "") : entry.relation == 1 ? NSLocalizedString("子任务", comment: "") : NSLocalizedString("分支", comment: ""))
                            }
                            SessionActivityMark(activity: activity)
                        }
                        .frame(minHeight: titleHeight)
                        HStack(spacing: 4) {
                            if entry.sessionID.isEmpty {
                                if detail.folder { Image(systemName: "folder").font(.footnote).accessibilityHidden(true) }
                                Text(verbatim: detail.text)
                            } else {
                                Text(verbatim: liveDetail)
                                    .truncationMode(entry.displayPreview.isEmpty ? .middle : .tail)
                                if !entry.tasks.isEmpty {
                                    Spacer(minLength: 2)
                                    SessionTaskCount(tasks: entry.tasks).layoutPriority(1)
                                }
                            }
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(minHeight: detailHeight)
                    }
                    .lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if relatedCount == 0 && !time.isEmpty { metadata(time) }
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(verbatim: entry.sessionID.isEmpty || avatar != nil ? entry.tool : ""))
            .accessibilityIdentifier("open-" + entry.id)
            if relatedCount > 0, let openRelated {
                Button(action: openRelated) { metadata(time) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(format: NSLocalizedString("查看 %1$@ 条关联会话", comment: ""), "\(relatedCount)"))
                    .accessibilityValue(Text(verbatim: time))
                    .accessibilityIdentifier("related-" + entry.id)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(selected ? SidekickStyle.prompt : Color.clear, in: .rect(cornerRadius: 14))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var liveDetail: String {
        let folder = entry.folder ?? ""
        let description = entry.displayPreview.isEmpty || entry.displayPreview == title ? folder : entry.displayPreview
        let name = avatar?.name ?? entry.tool
        let detail = [name, description].filter { !$0.isEmpty && $0 != title }.joined(separator: " · ")
        return detail.isEmpty ? NSLocalizedString("暂无消息预览", comment: "") : detail
    }

    private var symbol: String {
        if entry.terminal { return "terminal" }
        return switch entry.relation {
        case 1: "list.bullet.indent"
        case 2: "arrow.triangle.branch"
        default: "text.bubble"
        }
    }

    private func metadata(_ time: String) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(verbatim: time).foregroundStyle(.secondary).frame(minHeight: titleHeight)
            HStack(spacing: 4) {
                if relatedCount > 0 {
                    Image(systemName: "square.3.layers.3d").font(.footnote)
                    Text(verbatim: String(relatedCount))
                }
            }
            .foregroundStyle(SidekickStyle.accent)
            .frame(minHeight: detailHeight)
        }
        .font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(minWidth: 48, minHeight: 48, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false).contentShape(Rectangle())
    }
}

struct SessionTaskCount: View {
    let tasks: [SessionTask]

    var body: some View {
        let running = tasks.filter(\.active).count
        let tint = running > 0 ? SidekickStyle.accent : Color.secondary
        HStack(spacing: 4) {
            Image(systemName: "list.bullet.indent")
            Text(verbatim: running > 0 ? "\(running)/\(tasks.count)" : String(tasks.count))
                .monospacedDigit()
        }
        .font(.caption.weight(.medium))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(tint).fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(tint.opacity(0.09), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(format: NSLocalizedString("子任务 %1$@ 项，%2$@ 项执行中", comment: ""),
                                                  String(tasks.count), String(running))))
    }
}

private struct SessionActivityMark: View {
    let activity: Int

    var body: some View {
        Group {
            switch activity {
            case 2: ProgressView().controlSize(.mini).accessibilityLabel("生成中")
            case 3: Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityLabel("待审批")
            case 4: Image(systemName: "questionmark.bubble.fill").foregroundStyle(SidekickStyle.accent).accessibilityLabel("待回答")
            case 5: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("会话异常")
            default: EmptyView()
            }
        }
        .font(.caption).fixedSize()
    }
}
