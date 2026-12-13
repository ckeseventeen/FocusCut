import SwiftUI
import AppKit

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

    var shortTitle: String {
        switch self {
        case .gradientMidnight: return "午夜"
        case .gradientWarm: return "暖暮"
        case .solidSlate: return "石板"
        }
    }

    static func displayTitle(for value: String) -> String {
        if let builtin = WallpaperOption(rawValue: value) {
            return builtin.title
        }
        if value.hasPrefix("assets/") || value.hasPrefix("media/") {
            let filename = URL(fileURLWithPath: value).lastPathComponent
            return "自定义图片（\(filename)）"
        }
        return value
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

    var shortTitle: String {
        switch self {
        case .blurBackground: return "虚化"
        case .circle: return "圆形"
        case .off: return "关闭"
        }
    }

    var systemImage: String {
        switch self {
        case .blurBackground: return "person.crop.circle.dashed"
        case .circle: return "person.crop.circle"
        case .off: return "eye.slash"
        }
    }

    static func displayTitle(for value: String) -> String {
        PortraitModeOption(rawValue: value)?.title ?? value
    }
}

/// 画中画人像四角位置选项。
enum PortraitCornerOption: String, CaseIterable, Identifiable {
    case bottomRight = "bottom_right"
    case bottomLeft = "bottom_left"
    case topRight = "top_right"
    case topLeft = "top_left"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bottomRight: return "右下"
        case .bottomLeft: return "左下"
        case .topRight: return "右上"
        case .topLeft: return "左上"
        }
    }

    var swiftUIAlignment: Alignment {
        switch self {
        case .bottomRight: return .bottomTrailing
        case .bottomLeft: return .bottomLeading
        case .topRight: return .topTrailing
        case .topLeft: return .topLeading
        }
    }

    static func displayTitle(for value: String) -> String {
        PortraitCornerOption(rawValue: value)?.title ?? "右下"
    }
}

/// 预览壁纸渲染：支持内置渐变和自定义导入图片壁纸。
struct WallpaperView: View {

    let name: String
    var packageRoot: URL? = nil

    var body: some View {
        if let customImage = loadCustomNSImage() {
            GeometryReader { proxy in
                Image(nsImage: customImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            }
        } else {
            builtinWallpaper
        }
    }

    @ViewBuilder
    private var builtinWallpaper: some View {
        switch WallpaperOption(rawValue: name) ?? .gradientMidnight {
        case .gradientMidnight:
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0x0F172A), Color(hex: 0x1E1B4B), Color(hex: 0x311B4F)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(hex: 0x3B82F6, opacity: 0.48), .clear],
                    center: .topLeading,
                    startRadius: 10,
                    endRadius: 340
                )
                RadialGradient(
                    colors: [Color(hex: 0xA855F7, opacity: 0.36), .clear],
                    center: .bottomTrailing,
                    startRadius: 10,
                    endRadius: 320
                )
            }

        case .gradientWarm:
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0xFBD2A5), Color(hex: 0xF09B7A), Color(hex: 0xC86B85)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(hex: 0xFFF3E0, opacity: 0.55), .clear],
                    center: .topLeading,
                    startRadius: 10,
                    endRadius: 300
                )
                RadialGradient(
                    colors: [Color(hex: 0x9F4A68, opacity: 0.35), .clear],
                    center: .bottomTrailing,
                    startRadius: 10,
                    endRadius: 300
                )
            }

        case .solidSlate:
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0x242A35), Color(hex: 0x1B2028)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color.white.opacity(0.08), .clear],
                    center: .top,
                    startRadius: 5,
                    endRadius: 280
                )
            }
        }
    }

    private func loadCustomNSImage() -> NSImage? {
        guard let packageRoot,
              name.hasPrefix("assets/") || name.hasPrefix("media/"),
              !name.contains("..") else {
            return nil
        }
        let rootPath = packageRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let fileURL = packageRoot.appendingPathComponent(name).standardizedFileURL.resolvingSymlinksInPath()
        guard fileURL.path.hasPrefix(prefix) else { return nil }
        return NSImage(contentsOf: fileURL)
    }
}
