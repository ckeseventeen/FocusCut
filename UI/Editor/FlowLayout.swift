import SwiftUI

/// 自动换行的横向排布，用于文稿区的逐词显示。
///
/// 注意：这里必须写 `SwiftUI.Layout`——`FocusCutCore` 里已经有一个顶层的 `Layout` 枚举
/// （EDL 的画面布局类型），同模块内不限定会解析到它。
struct FlowLayout: SwiftUI.Layout {

    /// 词与词之间的间距。
    var spacing: CGFloat
    /// 行与行之间的间距。
    var lineSpacing: CGFloat

    init(spacing: CGFloat, lineSpacing: CGFloat) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: SwiftUI.Layout.Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let itemProposal = maxWidth.isFinite ? ProposedViewSize(width: maxWidth, height: nil) : .unspecified
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(itemProposal)
            let size = CGSize(width: min(rawSize.width, maxWidth), height: rawSize.height)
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
        cache: inout ()
    ) {
        let itemProposal = ProposedViewSize(width: bounds.width, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(itemProposal)
            let size = CGSize(width: min(rawSize.width, bounds.width), height: rawSize.height)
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
}
