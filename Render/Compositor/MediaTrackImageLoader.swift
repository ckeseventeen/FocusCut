import Foundation
import CoreGraphics
import ImageIO
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 媒体轨与自定义图片壁纸加载工具（支持 `.mov/.mp4/.m4v` 视频及 `.png/.jpg/.heic/.webp` 静态图片）。
public enum MediaTrackImageLoader {

    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "qt"]
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif"]

    public static func isVideoTrack(_ track: Track) -> Bool {
        let ext = URL(fileURLWithPath: track.file).pathExtension.lowercased()
        return videoExtensions.contains(ext)
    }

    public static func isImageTrack(_ track: Track) -> Bool {
        let ext = URL(fileURLWithPath: track.file).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    /// 安全加载工程包内的静态图片（防路径穿越）。
    public static func loadCGImage(relativePath: String, in package: ProjectPackage) -> CGImage? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("..") else {
            return nil
        }
        let rootPath = package.root.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let fileURL = package.root.appendingPathComponent(relativePath).standardizedFileURL.resolvingSymlinksInPath()
        guard fileURL.path.hasPrefix(rootPrefix),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return loadCGImage(at: fileURL)
    }

    public static func loadCGImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// 若 `style.wallpaper` 指向自定义工程图片（如 `assets/wallpaper_xxx.png`），则加载其 `CGImage`。
    public static func loadCustomWallpaper(for style: Style, in package: ProjectPackage) -> CGImage? {
        guard style.wallpaper.hasPrefix("assets/") || style.wallpaper.hasPrefix("media/") else {
            return nil
        }
        return loadCGImage(relativePath: style.wallpaper, in: package)
    }

    /// 加载指定轨道类型的静态图片（若该轨道为外部导入的图片文件）。
    public static func loadStaticTrackImage(
        for type: TrackType,
        package: ProjectPackage,
        project: Project
    ) -> CGImage? {
        guard let track = project.tracks.first(where: { $0.type == type }),
              isImageTrack(track) else {
            return nil
        }
        return loadCGImage(relativePath: track.file, in: package)
    }
}
