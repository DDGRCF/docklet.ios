import SwiftUI
import PhotosUI
import QuickLook

/// 每份 PreviewFile 持有只读私有副本。仅在同一群、同一副本、暂存期内复用上传回执。
@MainActor final class GroupMedia {
    struct Receipt {
        let room: String
        let key: String
        let expires: ContinuousClock.Instant
    }
    private var receipts: [UUID: Receipt] = [:]

    func reset() { receipts.removeAll() }

    func retain(_ ids: [UUID]) { receipts = receipts.filter { ids.contains($0.key) } }

    func upload(_ files: [PreviewFile], room: String, link: any ChatChannel,
                current: @MainActor () -> (any ChatChannel)?) async throws -> [String] {
        guard (1...6).contains(files.count) else { throw LinkError.limit }
        var keys: [String] = []
        for file in files {
            try Task.checkCancellation()
            guard current() === link else { throw LinkError.offline }
            if let receipt = receipts[file.id], receipt.room == room, receipt.expires > .now {
                keys.append(receipt.key)
                continue
            }
            let bytes = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file.url) }.value
            let (key, _) = try await MediaCache.upload(bytes, name: file.name, to: .group(room), channel: link) {
                guard current() === link else { throw LinkError.offline }
            } progress: { _, _ in }
            receipts[file.id] = Receipt(room: room, key: key, expires: .now.advanced(by: .seconds(540)))
            keys.append(key)
        }
        return keys
    }
}

struct GroupFilePicker: View {
    @Binding var files: [PreviewFile]
    @State private var importing = false
    @State private var photos = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var selection: AttachmentSelection?
    @State private var error: String?

    var body: some View {
        Menu {
            Button("选择照片或视频", systemImage: "photo.on.rectangle") { photos = true }
            Button("选择文件", systemImage: "paperclip") { importing = true }
        } label: {
            Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("添加附件")
        .disabled(files.count >= 6)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do {
                let urls = try result.get()
                if urls.count + files.count > 6 {
                    error = NSLocalizedString("每条群消息最多添加 6 个附件", comment: "")
                } else if !urls.isEmpty { selection = AttachmentSelection(files: urls) }
            } catch { self.error = error.localizedDescription }
        }
        .photosPicker(isPresented: $photos, selection: $picked, maxSelectionCount: max(1, 6 - files.count),
                      selectionBehavior: .ordered, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            selection = AttachmentSelection(photos: items)
            picked = []
        }
        .sheet(item: $selection) { items in
            AttachmentReview(chat: nil, selection: items) { files.append(contentsOf: $0) }
        }
        .alert(Text(verbatim: error ?? ""), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {}
    }
}

struct GroupAttachment: View {
    let file: GroupFile
    let cache: MediaCache
    let channel: @MainActor () -> (any ChatChannel)?
    @State private var original: PreviewFile?
    @State private var preview: URL?
    @State private var opening = false
    @State private var error: String?

    private func read(_ limit: Int) async throws -> MediaPayload {
        guard let link = channel(), file.id.hasPrefix("agf-"), file.hash.count == 32 else { throw LinkError.invalid }
        return try await cache.read(file.id, expected: file.hash, limit: limit, channel: link) {
            guard channel() === link else { throw LinkError.offline }
        }
    }

    var body: some View {
        let fields = file.fields
        let format = InlineMedia(name: file.name, mime: fields.string("mime_type"), kind: fields.number("kind"))
        let info = Timeline.Attachment(path: "", format: format, size: fields.number("size_bytes"),
                                       thumbnail: fields.string("thumbnail").isEmpty ? nil : fields.bytes("thumbnail"))
        ChatAttachment(chat: nil, id: file.id, name: file.name, hash: file.hash,
                       access: AttachmentAccess(info: info, connected: channel() != nil, read: read, open: { opening = true }))
            .disabled(opening)
            .overlay { if opening { ProgressView() } }
            .task(id: opening) {
                guard opening else { return }
                defer { opening = false }
                do {
                    let data = try await read(PreviewFile.uploadLimit)
                    let name = try MediaCache.downloadName(file.name, mime: data.mime)
                    let bytes = data.data
                    let temp = try await Task.detached(priority: .userInitiated) {
                        try PreviewFile(data: bytes, name: name)
                    }.value
                    try Task.checkCancellation()
                    original = temp
                    preview = temp.url
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
            .quickLookPreview($preview)
            .onChange(of: preview) { if preview == nil { original = nil } }
            .alert(Text(verbatim: error ?? ""), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {}
    }
}
