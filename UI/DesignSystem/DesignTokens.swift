import SwiftUI

/// 界面设计变量（docs/ui.md §4）。
///
/// T-22 产出 3 套方案供人试用选择；选定后把对应方案的数值写回 ui.md §4。
/// 视图代码里不出现任何颜色、字号、间距字面量，一律从这里取。
///
/// 约定：3 套方案共用同一个强调色 `#0A84FF`（ui.md「强调色只用 1 个」），
/// 差别在布局、底色和圆角，不在配色数量。
struct DesignTokens: Sendable, Equatable {

    /// 剪辑台的布局方案。
    enum Layout: String, Sendable, CaseIterable {
        /// 文稿 | 预览 | 样式 三栏并排，时间条贴底（idea-brief 的线框）。
        case nativeThreeColumn
        /// 预览占上半部，文稿与样式在下半部左右分栏。
        case previewFirst
        /// 文稿占左侧大栏，右侧上预览下样式。
        case transcriptFirst
    }

    /// 样式面板的排布方向。
    enum StyleAxis: Sendable, Equatable {
        case vertical
        case horizontal
    }

    // MARK: - 颜色

    struct Palette: Sendable, Equatable {
        let windowBackground: Color
        let cardBackground: Color
        let textPrimary: Color
        let textSecondary: Color
        let textWeak: Color
        let border: Color
        let accent: Color
        let onAccent: Color
        let success: Color
        let warning: Color
        let danger: Color
        let recording: Color
    }

    // MARK: - 字号

    struct TypeScale: Sendable, Equatable {
        let caption: CGFloat
        let body: CGFloat
        let title: CGFloat
        let headline: CGFloat
        let display: CGFloat
        /// 正文行高倍数（ui.md：正文行高 1.5）。
        let bodyLineHeightMultiple: CGFloat

        /// 正文行间距：SwiftUI 的 `lineSpacing` 是「行间额外空白」，
        /// 这里按 `字号 × (倍数 - 1)` 换算，保证视觉行高等于倍数。
        var bodyLineSpacing: CGFloat {
            body * (bodyLineHeightMultiple - 1)
        }
    }

    // MARK: - 间距

    struct Spacing: Sendable, Equatable {
        let xxs: CGFloat
        let xs: CGFloat
        let s: CGFloat
        let m: CGFloat
        let l: CGFloat
        let xl: CGFloat
        /// 面板内边距。
        let panelPadding: CGFloat
    }

    // MARK: - 圆角

    struct Radii: Sendable, Equatable {
        let control: CGFloat
        let card: CGFloat
        let overlay: CGFloat
    }

    // MARK: - 阴影

    struct Shadow: Sendable, Equatable {
        let smallColor: Color
        let smallRadius: CGFloat
        let smallY: CGFloat
        let largeColor: Color
        let largeRadius: CGFloat
        let largeY: CGFloat
    }

    // MARK: - 尺寸

    struct Metrics: Sendable, Equatable {
        /// 窗口最小宽度（ui.md §4）。
        let windowMinWidth: CGFloat
        /// 剪辑台窗口最小高度。
        let windowMinHeight: CGFloat
        /// 文稿栏固定宽度。`previewFirst` 布局不用这个值。
        let transcriptWidth: CGFloat
        /// 样式栏固定宽度。`previewFirst` 布局不用这个值。
        let styleWidth: CGFloat
        /// 样式栏固定高度（仅 `transcriptFirst` 用）。
        let styleHeight: CGFloat
        /// `previewFirst`：预览占主区高度的比例。
        let previewHeightRatio: CGFloat
        /// `previewFirst`：下半部文稿与样式的宽度比（文稿 : 样式）。
        let lowerTranscriptRatio: CGFloat
        /// 底部时间条高度。
        let timelineHeight: CGFloat
        /// 菜单栏录制器宽度。
        let menuBarWidth: CGFloat
        /// 导出面板宽度。
        let exportWidth: CGFloat
        /// 工程列表宽度。
        let projectListWidth: CGFloat
        /// 预览画布的宽高比（16:9）。
        let previewAspectRatio: CGFloat
    }

    let id: String
    let name: String
    let summary: String
    let layout: Layout
    let styleAxis: StyleAxis
    let palette: Palette
    let type: TypeScale
    let spacing: Spacing
    let radii: Radii
    let shadow: Shadow
    let metrics: Metrics
}

// MARK: - 3 套方案

extension DesignTokens {

    /// 方案 A：严格按 ui.md §4 的 macOS 原生默认风格。
    static let nativeThreeColumn = DesignTokens(
        id: "A",
        name: "A 原生三栏",
        summary: "ui.md §4 的默认数值，三栏并排 + 底部时间条，最接近 Screen Studio 的工作台",
        layout: .nativeThreeColumn,
        styleAxis: .vertical,
        palette: Palette(
            windowBackground: Color(hex: 0xF5F5F7),
            cardBackground: Color(hex: 0xFFFFFF),
            textPrimary: Color(hex: 0x1D1D1F),
            textSecondary: Color(hex: 0x6E6E73),
            textWeak: Color(hex: 0xAEAEB2),
            border: Color(hex: 0xD2D2D7),
            accent: Color(hex: 0x0A84FF),
            onAccent: Color(hex: 0xFFFFFF),
            success: Color(hex: 0x30D158),
            warning: Color(hex: 0xFFD60A),
            danger: Color(hex: 0xFF453A),
            recording: Color(hex: 0xFF375F)
        ),
        type: TypeScale(
            caption: 11, body: 13, title: 15, headline: 20, display: 28,
            bodyLineHeightMultiple: 1.5
        ),
        spacing: Spacing(xxs: 4, xs: 8, s: 12, m: 16, l: 24, xl: 32, panelPadding: 20),
        radii: Radii(control: 6, card: 10, overlay: 12),
        shadow: Shadow(
            smallColor: Color.black.opacity(0.06), smallRadius: 2, smallY: 1,
            largeColor: Color.black.opacity(0.10), largeRadius: 24, largeY: 8
        ),
        metrics: Metrics(
            windowMinWidth: 1120, windowMinHeight: 720,
            transcriptWidth: 320, styleWidth: 280, styleHeight: 0,
            previewHeightRatio: 0, lowerTranscriptRatio: 0,
            timelineHeight: 132, menuBarWidth: 320, exportWidth: 440,
            projectListWidth: 520, previewAspectRatio: 16.0 / 9.0
        )
    )

    /// 方案 B：预览优先，深色底。适合边看画面边改文字。
    static let previewFirst = DesignTokens(
        id: "B",
        name: "B 预览优先",
        summary: "预览占上半部，深色底让画面更显眼；文稿和样式缩到下半部",
        layout: .previewFirst,
        styleAxis: .vertical,
        palette: Palette(
            windowBackground: Color(hex: 0x1C1C1E),
            cardBackground: Color(hex: 0x2C2C2E),
            textPrimary: Color(hex: 0xF5F5F7),
            textSecondary: Color(hex: 0xA1A1A6),
            textWeak: Color(hex: 0x6E6E73),
            border: Color(hex: 0x3A3A3C),
            accent: Color(hex: 0x0A84FF),
            onAccent: Color(hex: 0xFFFFFF),
            success: Color(hex: 0x30D158),
            warning: Color(hex: 0xFFD60A),
            danger: Color(hex: 0xFF453A),
            recording: Color(hex: 0xFF375F)
        ),
        type: TypeScale(
            caption: 11, body: 13, title: 15, headline: 20, display: 28,
            bodyLineHeightMultiple: 1.5
        ),
        spacing: Spacing(xxs: 4, xs: 8, s: 12, m: 16, l: 24, xl: 32, panelPadding: 20),
        radii: Radii(control: 8, card: 14, overlay: 18),
        shadow: Shadow(
            smallColor: Color.black.opacity(0.30), smallRadius: 2, smallY: 1,
            largeColor: Color.black.opacity(0.45), largeRadius: 28, largeY: 10
        ),
        metrics: Metrics(
            windowMinWidth: 1120, windowMinHeight: 880,
            transcriptWidth: 0, styleWidth: 0, styleHeight: 0,
            previewHeightRatio: 0.5, lowerTranscriptRatio: 1.7,
            timelineHeight: 132, menuBarWidth: 320, exportWidth: 440,
            projectListWidth: 520, previewAspectRatio: 16.0 / 9.0
        )
    )

    /// 方案 C：文稿优先，暖浅色。适合以口播为主、画面只是佐证的场景。
    static let transcriptFirst = DesignTokens(
        id: "C",
        name: "C 文稿优先",
        summary: "文稿占左侧大栏，样式改成预览下方的横向条；暖浅底适合长时间读字",
        layout: .transcriptFirst,
        styleAxis: .horizontal,
        palette: Palette(
            windowBackground: Color(hex: 0xFBFAF8),
            cardBackground: Color(hex: 0xFFFFFF),
            textPrimary: Color(hex: 0x1D1D1F),
            textSecondary: Color(hex: 0x6E6E73),
            textWeak: Color(hex: 0xAEAEB2),
            border: Color(hex: 0xE5E2DC),
            accent: Color(hex: 0x0A84FF),
            onAccent: Color(hex: 0xFFFFFF),
            success: Color(hex: 0x30D158),
            warning: Color(hex: 0xFFD60A),
            danger: Color(hex: 0xFF453A),
            recording: Color(hex: 0xFF375F)
        ),
        type: TypeScale(
            caption: 11, body: 13, title: 15, headline: 20, display: 28,
            bodyLineHeightMultiple: 1.5
        ),
        spacing: Spacing(xxs: 4, xs: 8, s: 12, m: 16, l: 24, xl: 32, panelPadding: 20),
        radii: Radii(control: 4, card: 8, overlay: 12),
        shadow: Shadow(
            smallColor: Color.black.opacity(0.05), smallRadius: 2, smallY: 1,
            largeColor: Color.black.opacity(0.08), largeRadius: 20, largeY: 6
        ),
        metrics: Metrics(
            windowMinWidth: 1120, windowMinHeight: 720,
            transcriptWidth: 420, styleWidth: 0, styleHeight: 196,
            previewHeightRatio: 0, lowerTranscriptRatio: 0,
            timelineHeight: 132, menuBarWidth: 320, exportWidth: 440,
            projectListWidth: 520, previewAspectRatio: 16.0 / 9.0
        )
    )

    /// 全部候选方案，顺序即推荐顺序。
    static let all: [DesignTokens] = [nativeThreeColumn, previewFirst, transcriptFirst]
}

// MARK: - 环境注入

private struct DesignTokensKey: EnvironmentKey {
    static let defaultValue = DesignTokens.nativeThreeColumn
}

extension EnvironmentValues {
    var designTokens: DesignTokens {
        get { self[DesignTokensKey.self] }
        set { self[DesignTokensKey.self] = newValue }
    }
}

// MARK: - 十六进制颜色

extension Color {
    /// 用 `0xRRGGBB` 构造 sRGB 颜色。
    ///
    /// ui.md §4 的色值都是十六进制写法，直接照抄，避免手算小数引入误差。
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
