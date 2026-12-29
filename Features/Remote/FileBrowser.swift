import SwiftUI

extension View {
    func workspaceLinks(_ chat: RemoteChat?, open: @escaping (String) -> Void) -> some View {
        environment(\.openURL, OpenURLAction { url in
            if WorkspaceLink.external(url) { return .systemAction }
            guard let chat, chat.connected,
                  let path = WorkspaceLink.relative(url, cwd: chat.entry.cwd) else { return .discarded }
            open(path)
            return .handled
        })
    }
}

struct FileBrowser: View {
    let chat: RemoteChat
    let path: String
    let attach: (String) -> Void
    @Environment(PreviewRouter.self) private var previews
    @State private var rows: [Fields] = []
    @State private var loading = false
    @State private var request = 0
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
                Button("重试", systemImage: "arrow.clockwise") { request += 1 }
            }
            if loading { ProgressView() }
            ForEach(rows.indices, id: \.self) { i in
                let name = rows[i].string("name")
                let child = path.isEmpty ? name : path + "/" + name
                if rows[i].flag("is_dir") {
                    NavigationLink {
                        FileBrowser(chat: chat, path: child, attach: attach)
                    } label: {
                        Label(name, systemImage: "folder").lineLimit(2).truncationMode(.middle)
                    }
                } else {
                    Button {
                        previews.workspace(chat, path: child) { attach(child) }
                    } label: {
                        Label(name, systemImage: "doc").lineLimit(2).truncationMode(.middle)
                    }
                }
            }
        }
        .navigationTitle(path.isEmpty ? NSLocalizedString("工作区", comment: "") : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: request) {
            loading = true
            error = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let fields: Fields = ["session_id": chat.entry.sessionID, "cwd": chat.entry.cwd, "rel_path": path]
                let response = try await chat.link.call("list_dir", fields, "list_dir_resp")
                try Task.checkCancellation()
                rows = response.rows("entries")
                if response.flag("truncated") { error = NSLocalizedString("仅显示部分目录项，请使用搜索。", comment: "") }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct WorkspaceDocument {
    let chat: RemoteChat
    let path: String
    let read: WorkspaceRead
    let attach: (() -> Void)?
}

struct WorkspacePreview: View {
    let item: WorkspaceDocument
    let id: UUID
    @Environment(PreviewRouter.self) private var previews

    var body: some View {
        let read = item.read
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: item.path).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(read.size), countStyle: .file))
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.vertical, 8)
            Divider()
            if let file = read.copy {
                DocumentPreview(url: file.url, mime: "")
            } else {
                if !read.text.isEmpty {
                    SelectableSource(text: String(decoding: read.text, as: UTF8.self))
                    Text("已达到文件预览上限。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Spacer()
                    Image(systemName: "doc").font(.largeTitle).foregroundStyle(.secondary)
                }
                if read.size <= WorkspaceRead.downloadLimit {
                    Button("下载完整文件", systemImage: "arrow.down.circle") { previews.downloadFull(item, id: id) }
                        .buttonStyle(.borderedProminent).padding()
                } else {
                    Text("超出传输限制。").foregroundStyle(.secondary).padding()
                }
                if read.text.isEmpty { Spacer() }
            }
        }
        .toolbar {
            if let attach = item.attach {
                ToolbarItem(placement: .primaryAction) {
                    Button("引用文件", systemImage: "at") {
                        previews.dismiss { if item.chat.canWrite { attach() } }
                    }.disabled(!item.chat.canWrite)
                }
            }
        }
    }
}
