import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable private final class D3Installation {
    static let shared = D3Installation()
    var installed = D3Engine.installed
    var error: String?
    var task: Task<Void, Never>?

    func run(_ operation: @escaping @Sendable () async throws -> Void) {
        guard task == nil else { return }
        error = nil
        task = Task {
            defer { installed = D3Engine.installed; task = nil }
            do { try await operation() }
            catch is CancellationError {}
            catch let issue as URLError where issue.code == .cancelled {}
            catch D3Archive.Failure.invalid {
                self.error = NSLocalizedString("模型校验失败，请重新下载或选择当前的 d3.litertlm。", comment: "")
            } catch D3Archive.Failure.unavailable {
                self.error = NSLocalizedString("这台设备未通过 MLX 推理测试。", comment: "")
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct D3Settings: View {
    @AppStorage(D3Engine.key) private var enabled = false
    @State private var installation = D3Installation.shared
    @State private var importing = false
    @State private var deleting = false

    var body: some View {
        Form {
            Section {
                LabeledContent("D3 Lite", value: "MLX · 687 MB")
                if let task = installation.task {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(installation.installed ? "正在验证本机推理…" : "正在准备模型…")
                        Spacer()
                        Button("取消") { task.cancel() }
                    }
                } else if installation.installed {
                    Toggle("根据对话做动作", isOn: Binding(get: { enabled }, set: { value in
                        installation.run {
                            if value { try await D3Engine.shared.enable() }
                            else { await D3Engine.shared.disable() }
                        }
                    }))
                    Button("删除本机模型", role: .destructive) { deleting = true }
                } else {
                    Button("下载模型", systemImage: "arrow.down.circle") {
                        installation.run { try await D3Engine.shared.install(from: nil) }
                    }
                    Button("从文件导入", systemImage: "folder") { importing = true }
                }
            } footer: {
                Text("可直接选择 Android 使用的 d3.litertlm。启用后在本机分析最近的公开对话，不上传正文。低电量模式或减少动态效果开启时暂停。")
            }
            if let error = installation.error {
                Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("伙伴动作")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): installation.run { try await D3Engine.shared.install(from: url) }
            case .failure(let error): installation.error = error.localizedDescription
            }
        }
        .confirmationDialog("删除本机模型", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除本机模型", role: .destructive) { installation.run { try await D3Engine.shared.remove() } }
        }
    }
}
