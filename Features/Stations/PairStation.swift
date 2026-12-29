import SwiftUI
import VisionKit

struct PairStation: View {
    let origin: URL
    let submit: (Enrollment) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var enrollment: Enrollment?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let enrollment {
                    confirmation(enrollment)
                } else if let error {
                    ContentUnavailableView {
                        Label("无法识别工作站", systemImage: "qrcode")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重新扫码") { self.error = nil }.buttonStyle(.borderedProminent)
                    }
                } else if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    VStack(spacing: 20) {
                        QRScanner(result: scan)
                            .clipShape(.rect(cornerRadius: 24))
                            .accessibilityLabel("扫描工作站二维码")
                        Text("在电脑终端运行 **docklet setup**，将二维码放进取景框。")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                } else {
                    ContentUnavailableView("相机不可用", systemImage: "camera",
                        description: Text("请确认此设备支持扫码，并在系统设置中允许 Docklet 使用相机。"))
                }
            }
            .navigationTitle("配对工作站").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }

    private func scan(_ payload: String?) {
        guard let payload else {
            error = NSLocalizedString("无法启动相机，请检查相机权限。", comment: "")
            return
        }
        do {
            enrollment = try Enrollment(payload: payload, origin: origin)
        } catch RelayFailure.origin {
            error = NSLocalizedString("二维码中的中继与当前账号不一致。", comment: "")
        } catch {
            self.error = NSLocalizedString("请扫描电脑上运行 docklet setup 后显示的二维码。", comment: "")
        }
    }

    private func confirmation(_ value: Enrollment) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 12) {
                    Image(systemName: "desktopcomputer").font(.largeTitle).foregroundStyle(SidekickStyle.accent)
                    Text(verbatim: value.name).font(.title2.bold())
                    Text(verbatim: origin.absoluteString).font(.footnote.monospaced()).foregroundStyle(.secondary)
                }
                VStack(spacing: 16) {
                    Text("核对码").font(.subheadline).foregroundStyle(.secondary)
                    Text(verbatim: value.checkCode).font(.largeTitle.monospaced().weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Divider()
                    LabeledContent("公钥指纹") { Text(verbatim: value.fingerprint).font(.body.monospaced()) }
                }
                .padding(24)
                .background(SidekickStyle.surface, in: .rect(cornerRadius: 22))
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(SidekickStyle.rule) }
                .privacySensitive()
                if value.action == .login {
                    Text("请与电脑上的名称、核对码和指纹逐项核对。确认后，这台电脑将登录你的账号并与本机配对。")
                } else {
                    Text("请与电脑上的名称、核对码和指纹逐项核对。一致后再允许本机连接这台电脑。")
                }
                Button {
                    submit(value)
                    dismiss()
                } label: {
                    Group {
                        if value.action == .login { Text("授权登录并配对") }
                        else { Text("确认配对") }
                    }
                    .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("confirmPairing")
                Button("重新扫码") { enrollment = nil }
            }
            .frame(maxWidth: 400)
            .multilineTextAlignment(.center)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(SidekickStyle.paper)
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let result: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(result) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        Task { @MainActor in
            guard !coordinator.finished else { return }
            do { try scanner.startScanning() } catch { coordinator.finish(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finished = true
        scanner.stopScanning()
        scanner.delegate = nil
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let result: (String?) -> Void
        var finished = false
        init(_ result: @escaping (String?) -> Void) { self.result = result }

        func finish(_ payload: String?) {
            guard !finished else { return }
            finished = true
            result(payload)
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                if let text = barcode.payloadStringValue {
                    scanner.stopScanning()
                    finish(text)
                    return
                }
            }
        }
    }
}
