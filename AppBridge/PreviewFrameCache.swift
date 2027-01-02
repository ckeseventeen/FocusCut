import Foundation
import CoreGraphics

/// 预览解码帧有界 LRU 缓存（避免改样式/字幕/拖动重复触发 `AVAssetImageGenerator` 解帧）。
struct PreviewFrameCache {

    struct Key: Hashable {
        let genKey: String
        let mediaUs: Int64
        let toleranceUs: Int64
    }

    private static let maxEntries = 12

    private var entries: [Key: CGImage] = [:]
    private var order: [Key] = []

    private(set) var hits: Int = 0
    private(set) var misses: Int = 0

    mutating func lookup(_ key: Key) -> CGImage? {
        guard let image = entries[key] else {
            misses += 1
            return nil
        }
        hits += 1
        if order.last != key {
            order.removeAll { $0 == key }
            order.append(key)
        }
        return image
    }

    mutating func insert(_ image: CGImage, for key: Key) {
        if entries[key] == nil && entries.count >= Self.maxEntries,
           let oldest = order.first {
            order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        entries[key] = image
        if order.last != key {
            order.removeAll { $0 == key }
            order.append(key)
        }
    }

    mutating func reset() {
        entries.removeAll()
        order.removeAll()
        hits = 0
        misses = 0
    }
}

/// 预览帧按当前段落布局与样式按需决定需解码的轨道集合（与 `FrameCanvasRenderer.drawScene` 保持一致）。
struct PreviewTrackDemand: Equatable {
    let layout: Layout
    let needsMac: Bool
    let needsIOS: Bool
    let needsCamera: Bool

    static func resolve(project: Project, timeline: Timeline, sourceUs: Int64) -> PreviewTrackDemand {
        let activeSegment = TimelineSegmentBuilder.segment(atSourceUs: sourceUs, in: timeline.segments)
        let layout = activeSegment?.layout ?? .macWithPip
        let hasMacTrack = project.tracks.contains { $0.type == .macScreen }
        let hasIOSTrack = project.tracks.contains { $0.type == .iosScreen }
        let hasCameraTrack = project.tracks.contains { $0.type == .camera }
        let isCameraOnly = !hasMacTrack && !hasIOSTrack && hasCameraTrack

        if isCameraOnly {
            return PreviewTrackDemand(layout: layout, needsMac: false, needsIOS: false, needsCamera: true)
        }
        if layout == .iosShowcase {
            return PreviewTrackDemand(
                layout: layout,
                needsMac: !hasIOSTrack && hasMacTrack,
                needsIOS: hasIOSTrack,
                needsCamera: false
            )
        }
        return PreviewTrackDemand(
            layout: layout,
            needsMac: hasMacTrack,
            needsIOS: false,
            needsCamera: hasCameraTrack && project.style.portraitMode != "off"
        )
    }
}
