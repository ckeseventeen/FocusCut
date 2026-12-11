import SwiftUI

/// 壁纸选项（`project.json` 的 `style.wallpaper` 取值）。
enum WallpaperOption: String, CaseIterable, Identifiable, Equatable {
    case gradientMidnight = "gradient_midnight"
    case gradientWarm = "gradient_warm"
    case solidSlate = "solid_slate"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gradientMidnight: return "午夜渐变"
        case .gradientWarm: return "暖色渐变"
        case .solidSlate: return "石板纯色"
        }
    }
}

/// 人像模式选项（`project.json` 的 `style.portraitMode` 取值）。
enum PortraitModeOption: String, CaseIterable, Identifiable, Equatable {
    case blurBackground = "blur_background"
    case circle
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blurBackground: return "虚化背景"
        case .circle: return "圆形"
        case .off: return "关闭"
        }
    }
}

/// 壁纸的骨架渲染。
///
/// 骨架阶段用渐变示意；真实壁纸资源由 W3 的 T-17 之后补。
struct WallpaperView: View {

    let name: String

    var body: some View {
        switch WallpaperOption(rawValue: name) ?? .gradientMidnight {
        case .gradientMidnight:
            LinearGradient(
                colors: [Color(hex: 0x1B2A4A), Color(hex: 0x3B1E54)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .gradientWarm:
            LinearGradient(
                colors: [Color(hex: 0xF6D9B8), Color(hex: 0xE88D67)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .solidSlate:
            Color(hex: 0x2B303A)
        }
    }
}
