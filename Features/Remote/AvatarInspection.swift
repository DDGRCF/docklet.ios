import Foundation

/// 键盘只改变可见高度。按可用宽度决定分栏，避免编辑昵称时重建输入框。
struct AvatarEditorLayout {
    let inset: CGFloat
    let previewWidth: CGFloat?
    let imageSize: CGFloat
    let columns: Int
    let tileSize: CGFloat
    let controlsWidth: CGFloat
    static let gap: CGFloat = 24
    static let tileGap: CGFloat = 10

    init(size: CGSize, accessible: Bool) {
        inset = size.width >= 620 ? 20 : 16
        let available = max(0, size.width - 2 * inset)
        if !accessible, size.width >= 620 {
            let width = min(400, floor(available * 0.43))
            previewWidth = width
            controlsWidth = available - width - Self.gap
            imageSize = min(width - 20, max(188, min(336, size.height - 224)))
        } else {
            previewWidth = nil
            controlsWidth = min(available, 560)
            imageSize = min(controlsWidth, max(156, min(248, size.height * 0.32)))
        }
        columns = accessible ? (controlsWidth < 370 ? 1 : 2) : (controlsWidth < 288 ? 2 : 3)
        let cell = (controlsWidth + Self.tileGap) / CGFloat(columns) - Self.tileGap
        tileSize = max(0, min(112, floor(cell) - 4))
    }
}

/// 查看姿态与实际成长分离。预览结束后重新显示当前成长原图。
struct AvatarInspection {
    struct Playback: Identifiable {
        let id = UUID()
        let action: String
    }
    var stage: Int?
    var yaw: Float = 0
    var zoom: CGFloat = 1
    var playback: Playback?

    var adjusted: Bool { yaw != 0 || zoom != 1 }

    mutating func recenter() {
        self = Self(stage: stage)
    }

    mutating func play(_ action: String) {
        self = Self(playback: Playback(action: action))
    }

    func magnified(by factor: CGFloat) -> CGFloat {
        min(2, max(0.72, zoom * factor))
    }

    static func rotation(for drag: CGSize) -> Float {
        guard abs(drag.width) > abs(drag.height) else { return 0 }
        return Float(drag.width) * 0.025
    }

    mutating func rotate(by delta: Float) {
        guard delta != 0 else { return }
        // 旋转图集只包含基础形象，转动时退出成长试看。
        stage = nil
        playback = nil
        yaw = (yaw + delta).truncatingRemainder(dividingBy: 2 * .pi)
    }
}
