import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// 按需解码当前帧，避免把长动图展开为整组全尺寸位图。
actor AttachmentFrames {
    private let source: CGImageSource
    private let count: Int
    private let gif: Bool
    private var position = 0

    init?(_ data: Data) {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(image) as String?,
              type == UTType.gif.identifier || type == UTType.webP.identifier,
              (2...600).contains(CGImageSourceGetCount(image)),
              let metadata = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height),
              width * height <= 8_000_000 else { return nil }
        source = image
        count = CGImageSourceGetCount(image)
        gif = type == UTType.gif.identifier
    }

    func next(expanded: Bool) -> (CGImage, Double)? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceShouldCache: false,
                                        kCGImageSourceThumbnailMaxPixelSize: expanded ? 1920 : 840]
        guard !Task.isCancelled,
              let frame = CGImageSourceCreateThumbnailAtIndex(source, position, options as CFDictionary) else { return nil }
        let metadata = CGImageSourceCopyPropertiesAtIndex(source, position, nil) as? [CFString: Any]
        let timing = metadata?[gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let raw = timing?[gif ? kCGImagePropertyGIFUnclampedDelayTime : kCGImagePropertyWebPUnclampedDelayTime] as? Double
        let duration = raw ?? (timing?[gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyWebPDelayTime] as? Double) ?? 0.1
        position = (position + 1) % count
        return (frame, duration.isFinite && duration >= 0.02 ? min(duration, 60) : 0.1)
    }
}

struct AnimatedAttachment: View {
    let frames: AttachmentFrames
    let cover: UIImage
    @Binding var playing: Bool
    var full = false
    @Environment(PreviewRouter.self) private var previews
    @Environment(\.scenePhase) private var scene
    @State private var current: UIImage?

    private var active: Bool {
        playing && (full ? previews.phase == .active : scene == .active && !previews.isPresenting)
    }

    var body: some View {
        Image(uiImage: current ?? cover).resizable().scaledToFit()
            .task(id: active) {
                guard active else { return }
                if !full {
                    while previews.playingInline >= 2 {
                        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    }
                    previews.playingInline += 1
                }
                defer { if !full { previews.playingInline -= 1 } }
                while !Task.isCancelled {
                    let start = ContinuousClock.now
                    guard let (frame, duration) = await frames.next(expanded: full), !Task.isCancelled else { break }
                    current = UIImage(cgImage: frame)
                    do { try await Task.sleep(until: start.advanced(by: .seconds(duration)), clock: .continuous) }
                    catch { return }
                }
            }
    }
}

/// 全屏播放器从当前路由持有的原件解码，单帧 WebP 也可以缩放。
struct AnimatedDocument: View {
    let url: URL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cover: UIImage?
    @State private var frames: AttachmentFrames?
    @State private var failed = false
    @State private var playing = false
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        Group {
            if let cover {
                GeometryReader { geometry in
                    let scale = min(5, max(1, zoom * magnification))
                    ScrollView([.horizontal, .vertical]) {
                        Group {
                            if let frames {
                                AnimatedAttachment(frames: frames, cover: cover, playing: $playing, full: true)
                            } else {
                                Image(uiImage: cover).resizable().scaledToFit()
                            }
                        }
                        .frame(width: geometry.size.width * scale, height: geometry.size.height * scale)
                    }
                    .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in
                        state = value.magnification
                    }.onEnded { value in
                        zoom = min(5, max(1, zoom * value.magnification))
                    })
                    .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
                }
            } else if failed {
                ContentUnavailableView("预览不可用", systemImage: "doc.badge.ellipsis")
            } else {
                ProgressView("正在准备预览…")
            }
        }
        .toolbar {
            if frames != nil {
                ToolbarItem(placement: .primaryAction) { PlaybackButton(playing: $playing) }
            }
        }
        .onChange(of: reduceMotion) { if reduceMotion { playing = false } }
        .task(id: url) {
            do {
                let (bytes, animation) = try await Task.detached(priority: .userInitiated) { [url] in
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    guard let size, size > 0, size <= 48 * 1024 * 1024 else { throw LinkError.limit }
                    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                    return (bytes, AttachmentFrames(bytes))
                }.value
                try Task.checkCancellation()
                guard let image = await ChatAttachment.image(bytes) else { throw LinkError.invalid }
                try Task.checkCancellation()
                frames = animation
                playing = !reduceMotion
                cover = image
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct PlaybackButton: View {
    @Binding var playing: Bool

    var body: some View {
        Button { playing.toggle() } label: {
            if playing { Label("暂停动图", systemImage: "pause.fill") }
            else { Label("播放动图", systemImage: "play.fill") }
        }
    }
}
