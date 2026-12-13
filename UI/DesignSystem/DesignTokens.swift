import SwiftUI
import AppKit

/// macOS 原生界面令牌。颜色采用系统语义色，自动响应浅色/深色外观和系统强调色。
struct DesignTokens: Sendable, Equatable {

    enum Layout: String, Sendable, CaseIterable {
        case nativeThreeColumn
    }

    enum StyleAxis: Sendable, Equatable {
        case vertical
    }

    struct Palette: Sendable, Equatable {
        let windowBackground: Color
        let chromeBackground: Color
        let cardBackground: Color
        let controlBackground: Color
        let controlHover: Color
        let border: Color
        let innerHighlight: Color
        let accentGlow: Color
        let textPrimary: Color
        let textSecondary: Color
        let textWeak: Color
        let accent: Color
        let onAccent: Color
        let success: Color
        let warning: Color
        let danger: Color
        let recording: Color
    }

    struct TypeScale: Sendable, Equatable {
        let caption: CGFloat
        let body: CGFloat
        let title: CGFloat
        let headline: CGFloat
        let display: CGFloat
        let bodyLineHeightMultiple: CGFloat

        var bodyLineSpacing: CGFloat { body * (bodyLineHeightMultiple - 1) }
    }

    struct Spacing: Sendable, Equatable {
        let xxs: CGFloat
        let xs: CGFloat
        let s: CGFloat
        let m: CGFloat
        let l: CGFloat
        let xl: CGFloat
        let panelPadding: CGFloat
    }

    struct Radii: Sendable, Equatable {
        let control: CGFloat
        let card: CGFloat
        let overlay: CGFloat
    }

    struct Shadow: Sendable, Equatable {
        let smallColor: Color
        let smallRadius: CGFloat
        let smallY: CGFloat
        let largeColor: Color
        let largeRadius: CGFloat
        let largeY: CGFloat
    }

    struct Metrics: Sendable, Equatable {
        let windowMinWidth: CGFloat
        let windowMinHeight: CGFloat
        let transcriptWidth: CGFloat
        let styleWidth: CGFloat
        let styleHeight: CGFloat
        let previewHeightRatio: CGFloat
        let lowerTranscriptRatio: CGFloat
        let timelineHeight: CGFloat
        let menuBarWidth: CGFloat
        let exportWidth: CGFloat
        let projectListWidth: CGFloat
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

    static let macNative = DesignTokens(
        id: "native",
        name: "macOS 原生",
        summary: "跟随系统外观与强调色的原生三栏剪辑工作台",
        layout: .nativeThreeColumn,
        styleAxis: .vertical,
        palette: Palette(
            windowBackground: Color(nsColor: .windowBackgroundColor),
            chromeBackground: Color(nsColor: .underPageBackgroundColor),
            cardBackground: Color(nsColor: .controlBackgroundColor),
            controlBackground: Color(nsColor: .textBackgroundColor),
            controlHover: Color(nsColor: .selectedContentBackgroundColor).opacity(0.18),
            border: Color(nsColor: .separatorColor),
            innerHighlight: Color(nsColor: .windowBackgroundColor).opacity(0.45),
            accentGlow: Color(nsColor: .controlAccentColor).opacity(0.12),
            textPrimary: .primary,
            textSecondary: .secondary,
            textWeak: Color(nsColor: .tertiaryLabelColor),
            accent: Color(nsColor: .controlAccentColor),
            onAccent: .white,
            success: .green,
            warning: .orange,
            danger: .red,
            recording: .red
        ),
        type: TypeScale(
            caption: 12, body: 14, title: 16, headline: 22, display: 30,
            bodyLineHeightMultiple: 1.4
        ),
        spacing: Spacing(xxs: 4, xs: 8, s: 12, m: 16, l: 24, xl: 32, panelPadding: 16),
        radii: Radii(control: 8, card: 12, overlay: 14),
        shadow: Shadow(
            smallColor: Color.black.opacity(0.12), smallRadius: 4, smallY: 1,
            largeColor: Color.black.opacity(0.22), largeRadius: 20, largeY: 8
        ),
        metrics: Metrics(
            windowMinWidth: 1180, windowMinHeight: 760,
            transcriptWidth: 320, styleWidth: 320, styleHeight: 204,
            previewHeightRatio: 0, lowerTranscriptRatio: 0,
            timelineHeight: 184, menuBarWidth: 392, exportWidth: 500,
            projectListWidth: 780, previewAspectRatio: 16.0 / 9.0
        )
    )

    static let all: [DesignTokens] = [macNative]

    static func byID(_ id: String) -> DesignTokens { macNative }
}

private struct DesignTokensKey: EnvironmentKey {
    static let defaultValue = DesignTokens.macNative
}

private struct IsOffscreenShotKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var designTokens: DesignTokens {
        get { self[DesignTokensKey.self] }
        set { self[DesignTokensKey.self] = newValue }
    }

    /// 离线截图模式开关（true 时规避 ImageRenderer 下 ScrollView 渲染空白）。
    var isOffscreenShot: Bool {
        get { self[IsOffscreenShotKey.self] }
        set { self[IsOffscreenShotKey.self] = newValue }
    }
}
