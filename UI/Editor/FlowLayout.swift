import SwiftUI

/// 自动换行的横向排布，用于文稿区的逐词显示。
///
/// 注意：这里必须写 `SwiftUI.Layout`——`FocusCutCore` 里已经有一个顶层的 `Layout` 枚举
/// （EDL 的画面布局类型），同模块内不限定会解析到它。
struct FlowLayout: SwiftUI.Layout {

    struct Cache {
        var sizes: [CGSize] = []
        var proposalWidth: CGFloat = -1
    }

    /// 词与词之间的间距。
    var spacing: CGFloat
    /// 行与行之间的间距。
    var lineSpacing: CGFloat

    init(spacing: CGFloat, lineSpacing: CGFloat) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    func makeCache(subviews: SwiftUI.Layout.Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: SwiftUI.Layout.Subviews) {
        cache.sizes.removeAll(keepingCapacity: true)
        cache.proposalWidth = -1
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: SwiftUI.Layout.Subviews,
        cache: inout Cache
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        ensureSizes(maxWidth: maxWidth, subviews: subviews, cache: &cache)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for size in cache.sizes {
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }

        return CGSize(width: min(widest, maxWidth), height: y + lineHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: SwiftUI.Layout.Subviews,
        cache: inout Cache
    ) {
        ensureSizes(maxWidth: bounds.width, subviews: subviews, cache: &cache)
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let size = cache.sizes[index]
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }

    private func ensureSizes(maxWidth: CGFloat, subviews: SwiftUI.Layout.Subviews, cache: inout Cache) {
        let sameWidth = (cache.proposalWidth == maxWidth)
            || (cache.proposalWidth.isFinite && maxWidth.isFinite && abs(cache.proposalWidth - maxWidth) < 0.5)
        if cache.sizes.count == subviews.count && sameWidth {
            return
        }
        let itemProposal = maxWidth.isFinite ? ProposedViewSize(width: maxWidth, height: nil) : .unspecified
        cache.sizes.removeAll(keepingCapacity: true)
        cache.sizes.reserveCapacity(subviews.count)
        for subview in subviews {
            let rawSize = subview.sizeThatFits(itemProposal)
            cache.sizes.append(CGSize(width: min(rawSize.width, maxWidth), height: rawSize.height))
        }
        cache.proposalWidth = maxWidth
    }
}
