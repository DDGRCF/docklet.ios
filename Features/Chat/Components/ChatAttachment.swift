import SwiftUI
import ImageIO
import QuickLookThumbnailing

/// 让不同会话复用内嵌缩略图、可见性、类型判定与预览大小限制。
struct AttachmentAccess {
    let info: Timeline.Attachment
    let connected: Bool
    let read: @MainActor (Int) async throws -> MediaPayload
    let open: @MainActor () -> Void
}

struct ChatAttachment: View {
    let chat: RemoteChat?
    let id: String
    let name: String
    let hash: Data
    var access: AttachmentAccess? = nil
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var loading = false
    @State private var loaded = false
    @State private var failed = false
    @State private var cover: UIImage?
    @State private var excerpt: String?
    @State private var frames: AttachmentFrames?
    @State private var playing = false
    @Environment(PreviewRouter.self) private var previews

    private var info: Timeline.Attachment? { access?.info ?? chat?.timeline.attachments[id] }
    private var connected: Bool { access?.connected ?? (chat?.connected == true) }
    private var active: Bool { visible && scene == .active && connected && !previews.isPresenting }
    private var format: InlineMedia { info?.format ?? .file }

    private var reservesCover: Bool {
        guard let info, format != .markdown, format != .text else { return false }
        return info.thumbnail != nil || format.automaticLimit(size: info.size) != nil
    }

    @ViewBuilder private var preview: some View {
        if let cover {
            if let frames {
                AnimatedAttachment(frames: frames, cover: cover, playing: $playing)
            } else {
                Image(uiImage: cover).resizable().scaledToFit()
                    .overlay {
                        if format == .video {
                            Image(systemName: "play.fill").padding(12).background(.regularMaterial, in: Circle())
                        }
                    }
            }
        } else if failed {
            Text("预览未载入，点按打开原件").font(.footnote).foregroundStyle(.secondary)
        } else {
            Image(systemName: format == .image ? "photo" : "doc").foregroundStyle(.tertiary)
        }
    }

    private func open() {
        if let access { access.open() }
        else if let chat { previews.open(chat, id: id, name: name, expected: hash) }
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                if reservesCover {
                    preview
                        .frame(maxWidth: .infinity)
                        .frame(height: format == .image ? 260 : 208)
                        .background(.primary.opacity(0.035))
                        .clipShape(.rect(cornerRadius: 10))
                } else if let excerpt {
                    Group {
                        if format == .markdown {
                            MessageProse(source: excerpt, term: "").allowsHitTesting(false)
                        } else {
                            Text(verbatim: excerpt).font(.footnote.monospaced()).lineLimit(8)
                        }
                    }
                    .multilineTextAlignment(.leading).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: 208, alignment: .topLeading)
                    .background(.primary.opacity(0.045), in: .rect(cornerRadius: 10))
                    .clipShape(.rect(cornerRadius: 10))
                }
                HStack(spacing: 8) {
                    AttachmentLabel(name: name, size: info?.size ?? 0, thumbnail: nil)
                    if loading { ProgressView().controlSize(.small) }
                    else if chat != nil || access != nil {
                        Image(systemName: cover != nil || excerpt != nil ? "arrow.up.left.and.arrow.down.right" : "arrow.down.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if failed && !reservesCover {
                    Text("预览未载入，点按打开原件").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(chat == nil && access == nil ? NSLocalizedString("离线副本不包含附件", comment: "") : NSLocalizedString("打开原件", comment: ""))
        .accessibilityIdentifier(cover == nil && excerpt == nil ? "attachment" : "inlinePreview")
        .disabled(id.isEmpty || chat?.busy == true || !connected)
        .overlay(alignment: .topTrailing) {
            if frames != nil {
                HStack(spacing: 0) {
                    PlaybackButton(playing: $playing)
                    Button("展开预览", systemImage: "arrow.up.left.and.arrow.down.right") { open() }
                }
                .buttonStyle(PreviewButtonStyle())
                .background(.regularMaterial, in: Capsule()).padding(6)
            }
        }
        .onChange(of: reduceMotion) { if reduceMotion { playing = false } }
        .onScrollVisibilityChange(threshold: format == .video ? 0.1 : 0.05) { visible = $0 }
        .task(id: active) {
            guard active else {
                loading = false
                if !visible || !connected || scene != .active {
                    cover = nil
                    frames = nil
                    loaded = false
                }
                if !connected { excerpt = nil }
                return
            }
            if excerpt != nil || loaded { return }
            await loadPreview()
        }
    }

    private func loadPreview() async {
        guard let info, !id.isEmpty else { return }
        failed = false
        do {
            if let hint = info.thumbnail {
                let image = await Self.image(hint)
                try Task.checkCancellation()
                cover = image
                if image != nil && format == .video { return }
            }
            guard let limit = format.automaticLimit(size: info.size) else { return }
            try await Task.sleep(for: .milliseconds(format == .video ? 240 : 160))
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            let payload: MediaPayload
            if let access { payload = try await access.read(limit) }
            else if let chat { payload = try await chat.readMedia(id, expected: hash, limit: limit) }
            else { return }
            try Task.checkCancellation()
            let image: UIImage?
            switch format {
            case .image:
                image = await Self.image(payload.data)
                let bytes = payload.data
                let animation = await Task.detached(priority: .utility) { AttachmentFrames(bytes) }.value
                try Task.checkCancellation()
                frames = animation
                playing = !reduceMotion
            case .pdf, .video: image = try await documentCover(payload.data)
            case .html, .svg:
                guard let source = String(data: payload.data, encoding: .utf8) else { throw LinkError.invalid }
                image = try await WebDocumentCover.render(source)
            case .markdown, .text:
                let text = String(decoding: payload.data.prefix(2048), as: UTF8.self)
                guard !text.contains("\0") else { throw LinkError.invalid }
                excerpt = String(text.split(separator: "\n", omittingEmptySubsequences: false).prefix(8).joined(separator: "\n").prefix(640))
                return
            case .file: return
            }
            try Task.checkCancellation()
            guard let image else { throw LinkError.invalid }
            cover = image
            loaded = true
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    static func image(_ data: Data) async -> UIImage? {
        let result = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 1200]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        return result.map { UIImage(cgImage: $0) }
    }

    private func documentCover(_ data: Data) async throws -> UIImage {
        let file = try PreviewFile(data: data, name: name)
        defer { withExtendedLifetime(file) {} }
        let request = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: 960, height: 640),
                                                   scale: 1, representationTypes: .thumbnail)
        let thumbnail = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        return thumbnail.uiImage
    }
}
