import UIKit
import BotMotion

/// 图集每格 96 × 96，动作各有 16 帧。裁剪仅创建对原图像的引用。
enum CabinSprites {
    static func frame(_ slot: Int, _ clip: CabinClip, _ step: Int) -> CGImage? {
        guard CabinCatalog.groups.contains(where: { $0.contains(slot) }),
              let image = UIImage(named: "play-\(slot)")?.cgImage else { return nil }
        let column = (step % 16 + 16) % 16
        return image.cropping(to: CGRect(x: 96 * column, y: 96 * clip.rawValue, width: 96, height: 96))
    }

    static func clip(_ action: String) -> CabinClip {
        switch action {
        case "thinking", "working", "read", "search": .focus
        case "jump", "clap", "celebrate", "done", "laugh": .catchBall
        case "wave", "salute": .waveRight
        case "spin": .orbit
        case "shy", "surprised": .earLeft
        default: .idle
        }
    }
}
