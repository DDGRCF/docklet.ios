import UIKit
import BotMotion

/// RoomAtlas 每格 96 × 96，动作各有 16 帧。成长条带为五个 384 × 384 的同姿态形象。
enum CabinSprites {
    static func frame(_ slot: Int, _ clip: CabinClip, _ step: Int) -> CGImage? {
        guard CabinCatalog.valid(slot), let image = UIImage(named: "play-\(slot)")?.cgImage else { return nil }
        let column = (step % 16 + 16) % 16
        return image.cropping(to: CGRect(x: 96 * column, y: 96 * clip.rawValue, width: 96, height: 96))
    }

    static func growth(_ slot: Int, _ stage: Int) -> CGImage? {
        guard CabinCatalog.valid(slot), (0...4).contains(stage),
              let image = UIImage(named: "growth-\(slot)")?.cgImage else { return nil }
        return image.cropping(to: CGRect(x: 384 * stage, y: 0, width: 384, height: 384))
    }

    static func signatureMark(_ slot: Int) -> String {
        switch slot {
        case 9, 10, 14, 24, 42, 44: "flame.circle.fill"
        case 7, 12, 26, 33, 36, 52: "bolt.circle.fill"
        case 0, 1, 5, 23, 28, 32, 45, 46, 50: "heart.circle.fill"
        case 13, 17, 34: "drop.circle.fill"
        case 19, 29: "music.note"
        case 2, 6, 30, 37, 47, 51: "pawprint.circle.fill"
        default: "star.circle.fill"
        }
    }

    static func symbol(_ action: String) -> String? {
        switch action {
        case "working": "gearshape.circle.fill"
        case "thinking", "watching": "ellipsis.circle.fill"
        case "summarizing", "read": "book.circle.fill"
        case "approval": "hand.raised.circle.fill"
        case "question", "confused": "questionmark.circle.fill"
        case "done", "celebrate": "checkmark.circle.fill"
        case "failed", "scared": "exclamationmark.circle.fill"
        case "dispatch", "connecting", "disconnected": "wifi.exclamationmark"
        case "stopped", "sleep_yawn": "moon.zzz.fill"
        case "love": "heart.circle.fill"
        case "coffee": "cup.and.saucer.fill"
        case "search": "magnifyingglass.circle.fill"
        default: nil
        }
    }

    static func clip(_ action: String) -> CabinClip {
        switch action {
        case "thinking", "working", "read", "coffee", "search", "summarizing", "approval", "question", "watching": .focus
        case "jump", "clap", "celebrate", "done", "laugh", "bow", "nod", "stretch": .catchBall
        case "wave", "salute", "peek_right", "proud": .waveRight
        case "peek", "love", "confused": .waveLeft
        case "spin", "dance", "party": .orbit
        case "shy", "surprised", "scared", "failed": .earLeft
        case "sleep_yawn": .earRight
        case "walk": .walkLeft
        case "signature": .signature
        default: .idle
        }
    }
}
