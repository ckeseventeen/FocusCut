import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 支持导入的外部素材大类。
public enum ImportedMediaKind: String, Sendable, CaseIterable {
    case video
    case audio
    case image
}

/// 外部素材映射到 FocusCut 工程的角色。
public enum ImportedTrackRole: String, Sendable, CaseIterable, Identifiable {
    case macScreen = "mac_screen"
    case iosScreen = "ios_screen"
    case camera
    case microphone
    case wallpaper

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .macScreen: return "主画面（屏幕 / 视频）"
        case .iosScreen: return "iOS 设备画面"
        case .camera: return "摄像头人像"
        case .microphone: return "独立音频 / 配音"
        case .wallpaper: return "自定义壁纸"
        }
    }

    public var systemImage: String {
        switch self {
        case .macScreen: return "film"
        case .iosScreen: return "iphone"
        case .camera: return "video"
        case .microphone: return "waveform"
        case .wallpaper: return "photo"
        }
    }
}

/// 单条待导入文件项。
public struct MediaImportItem: Sendable, Equatable {
    public let url: URL
    public let role: ImportedTrackRole?

    public init(url: URL, role: ImportedTrackRole? = nil) {
        self.url = url
        self.role = role
    }
}

/// 导入建工程结果。
public struct MediaImportReport: Sendable {
    public let package: ProjectPackage
    public let project: Project
    public let extractedAudioTrack: Bool
    public let importedFileCount: Int
}

/// 外部素材导入错误。
public enum MediaImportError: Error, LocalizedError, Sendable {
    case emptySelection
    case unsupportedFileType(String)
    case unreadableMedia(String)
    case zeroDuration(String)
    case audioExtractionFailed(String)
    case fileCopyFailed(String)
    case duplicateTrackRole(String)

    public var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "未选择任何可导入的素材文件"
        case .unsupportedFileType(let name):
            return "不支持的文件格式：\(name)（支持 MP4/MOV/M4V 视频、WAV/M4A/MP3/AAC/AIFF 音频、PNG/JPG/HEIC/WEBP 图片）"
        case .unreadableMedia(let detail):
            return "无法读取素材：\(detail)"
        case .zeroDuration(let name):
            return "素材时长为 0，无法导入：\(name)"
        case .audioExtractionFailed(let detail):
            return "音频提取失败：\(detail)"
        case .fileCopyFailed(let detail):
            return "复制素材文件失败：\(detail)"
        case .duplicateTrackRole(let role):
            return "导入选择中有多份素材映射到同一轨道（\(role)），请分批导入或明确指定轨道角色"
        }
    }
}
