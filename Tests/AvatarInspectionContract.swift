import Foundation

@main
struct AvatarInspectionContract {
    static func main() {
        let wide = AvatarEditorLayout(size: CGSize(width: 834, height: 720), accessible: false)
        let keyboard = AvatarEditorLayout(size: CGSize(width: 834, height: 280), accessible: false)
        precondition(wide.previewWidth == keyboard.previewWidth && wide.previewWidth != nil)
        precondition(wide.imageSize > keyboard.imageSize && wide.columns == 3)
        for width in [280, 320, 375, 507, 619, 620, 660, 768, 1024, 1366] {
            for accessible in [false, true] {
                let size = CGSize(width: width, height: 440)
                let layout = AvatarEditorLayout(size: size, accessible: accessible)
                precondition((layout.previewWidth != nil) == (width >= 620 && !accessible))
                precondition(layout.imageSize <= layout.previewWidth ?? layout.controlsWidth)
                let grid = CGFloat(layout.columns) * (layout.tileSize + AvatarEditorLayout.tileGap)
                precondition(grid - AvatarEditorLayout.tileGap <= layout.controlsWidth)
                precondition(layout.tileSize >= 44)
                if let left = layout.previewWidth {
                    precondition(left + layout.controlsWidth + AvatarEditorLayout.gap + 2 * layout.inset == size.width)
                    precondition(layout.controlsWidth >= 300)
                }
            }
        }

        var pose = AvatarInspection(stage: 4)
        pose.zoom = pose.magnified(by: 1.5)
        pose.recenter()
        precondition(pose.stage == 4 && !pose.adjusted)
        pose.rotate(by: AvatarInspection.rotation(for: CGSize(width: 7, height: -84)))
        precondition(!pose.adjusted && pose.stage == 4)
        pose.rotate(by: AvatarInspection.rotation(for: CGSize(width: 84, height: 7)))
        precondition(pose.adjusted && pose.stage == nil)
        precondition(pose.magnified(by: 0.1) == 0.72 && pose.magnified(by: 3) == 2)
        pose.play("wave")
        let previous = pose.playback?.id
        pose.play("wave")
        precondition(!pose.adjusted && pose.playback?.id != previous)
        pose.rotate(by: .pi / 8)
        precondition(pose.playback == nil)
    }
}
