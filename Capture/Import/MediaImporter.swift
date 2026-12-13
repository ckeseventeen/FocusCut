import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 外部素材导入服务（兼容 `schemaVersion = 1` 与 D4 原始素材只读规范）。
public enum MediaImporter {

    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "qt"]
    public static let audioExtensions: Set<String> = ["wav", "m4a", "mp3", "aac", "aiff", "aif", "caf", "flac"]
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif"]

    public static func classify(url: URL) -> ImportedMediaKind? {
        let ext = url.pathExtension.lowercased()
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        if imageExtensions.contains(ext) { return .image }
        return nil
    }

    /// 从一个或多个外部音视频/图片文件创建标准 `.focuscut` 工程包。
    public static func createProject(
        from items: [MediaImportItem],
        in workspaceDirectory: URL,
        projectName: String? = nil,
        imageDurationUs: Int64 = AppConstants.defaultImportedImageDurationUs
    ) async throws -> MediaImportReport {
        guard !items.isEmpty else { throw MediaImportError.emptySelection }

        let resolved = try MediaImportPlanner.resolveRoles(for: items)
        let baseName = MediaImportPlanner.sanitizedProjectName(
            projectName ?? items[0].url.deletingPathExtension().lastPathComponent
        )
        let packageURL = MediaImportPlanner.uniquePackageURL(baseName: baseName, in: workspaceDirectory)
        let package = ProjectPackage(root: packageURL)
        let manager = FileManager.default

        try manager.createDirectory(at: package.mediaDirectory, withIntermediateDirectories: true)
        try manager.createDirectory(at: package.dataDirectory, withIntermediateDirectories: true)
        try manager.createDirectory(at: package.derivedDirectory, withIntermediateDirectories: true)

        do {
            var tracks: [Track] = []
            var maxDurationUs: Int64 = 0
            var canvasWidth = 1920
            var canvasHeight = 1080
            var canvasFps = AppConstants.defaultFrameRate
            var hasExplicitAudio = false
            var primaryVideoURL: URL?
            var customWallpaperPath: String?

            for entry in resolved {
                switch entry.role {
                case .wallpaper:
                    customWallpaperPath = try importWallpaper(from: entry.url, into: package)

                case .microphone:
                    let wavURL = package.mediaDirectory.appendingPathComponent("mic.wav")
                    guard let info = try await MediaAudioExtractor.extractIfPresent(from: entry.url, to: wavURL) else {
                        throw MediaImportError.zeroDuration(entry.url.lastPathComponent)
                    }
                    hasExplicitAudio = true
                    maxDurationUs = max(maxDurationUs, info.durationUs)
                    tracks.append(Track(
                        id: "t_mic",
                        type: .microphone,
                        device: entry.url.lastPathComponent,
                        file: "media/mic.wav",
                        startOffsetUs: 0
                    ))

                case .macScreen, .iosScreen, .camera:
                    let trackInfo = try await MediaImportPlanner.copyVisualTrack(
                        from: entry.url,
                        kind: entry.kind,
                        role: entry.role,
                        into: package,
                        imageDurationUs: imageDurationUs
                    )
                    tracks.append(trackInfo.track)
                    maxDurationUs = max(maxDurationUs, trackInfo.durationUs)
                    if entry.role == .macScreen || primaryVideoURL == nil {
                        if entry.kind == .video { primaryVideoURL = entry.url }
                        if trackInfo.width > 0 && trackInfo.height > 0 {
                            canvasWidth = MediaImportPlanner.normalizedEven(min(3840, max(1280, trackInfo.width)))
                            canvasHeight = MediaImportPlanner.normalizedEven(min(2160, max(720, trackInfo.height)))
                        }
                        if trackInfo.fps > 0 {
                            canvasFps = max(24, min(AppConstants.defaultFrameRate, trackInfo.fps))
                        }
                    }
                }
            }

            var extractedAudio = false
            if !hasExplicitAudio, let videoSource = primaryVideoURL {
                let wavURL = package.mediaDirectory.appendingPathComponent("mic.wav")
                if let info = try await MediaAudioExtractor.extractIfPresent(from: videoSource, to: wavURL) {
                    extractedAudio = true
                    maxDurationUs = max(maxDurationUs, info.durationUs)
                    tracks.append(Track(
                        id: "t_mic",
                        type: .microphone,
                        device: "视频原声",
                        file: "media/mic.wav",
                        startOffsetUs: 0
                    ))
                }
            }

            guard !tracks.isEmpty, maxDurationUs > 0 else {
                throw MediaImportError.unreadableMedia("未能生成有效音视频轨道")
            }

            let hasCamera = tracks.contains { $0.type == .camera }
            let hasIOSOnly = tracks.contains { $0.type == .iosScreen }
                && !tracks.contains { $0.type == .macScreen }

            let style = Style(
                wallpaper: customWallpaperPath ?? "gradient_midnight",
                paddingPx: 48,
                cornerRadiusPx: 16,
                portraitMode: hasCamera ? "blur_background" : "off",
                iosBezelEnabled: tracks.contains { $0.type == .iosScreen },
                cursorEnabled: false,
                clickEffectEnabled: false,
                keystrokeOverlayEnabled: false
            )

            let project = Project(
                createdAt: ISO8601DateFormatter().string(from: Date()),
                state: .ready,
                canvas: Canvas(width: canvasWidth, height: canvasHeight, fps: canvasFps),
                style: style,
                tracks: tracks,
                sourceDurationUs: maxDurationUs
            )

            let initialTimeline = Timeline(segments: [
                Segment(
                    id: "seg_0001",
                    sourceStartUs: 0,
                    sourceEndUs: maxDurationUs,
                    status: .keep,
                    layout: hasIOSOnly ? .iosShowcase : .macWithPip,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                )
            ])

            try package.writeJSON(project, to: package.projectJSON)
            try package.writeJSON(initialTimeline, to: package.timelineJSON)
            try package.writeAtomically(Data(), to: package.mouseEventsJSONL)
            _ = try MediaIntegrity.recordChecksums(in: package)

            return MediaImportReport(
                package: package,
                project: project,
                extractedAudioTrack: extractedAudio,
                importedFileCount: resolved.count
            )
        } catch {
            try? manager.removeItem(at: packageURL)
            throw error
        }
    }

    /// 导入一张自定义图片到 `assets/` 目录作为画布壁纸，不触碰只读 `media/`（D4）。
    public static func importWallpaper(from imageURL: URL, into package: ProjectPackage) throws -> String {
        guard classify(url: imageURL) == .image else {
            throw MediaImportError.unsupportedFileType(imageURL.lastPathComponent)
        }
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw MediaImportError.unreadableMedia(imageURL.lastPathComponent)
        }

        let ext = imageURL.pathExtension.lowercased()
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let filename = "wallpaper_\(shortID).\(ext)"
        try FileManager.default.createDirectory(at: package.assetsDirectory, withIntermediateDirectories: true)
        let destination = package.assetsDirectory.appendingPathComponent(filename)
        do {
            try FileManager.default.copyItem(at: imageURL, to: destination)
        } catch {
            throw MediaImportError.fileCopyFailed(error.localizedDescription)
        }
        return "assets/\(filename)"
    }

    /// 向已有 `.focuscut` 工程补充或切换一条外部轨道（只追加新文件进 `media/`，绝不覆盖修改旧素材，满足 D4）。
    public static func attachTrack(
        from sourceURL: URL,
        role: ImportedTrackRole,
        into package: ProjectPackage
    ) async throws -> Project {
        if role == .wallpaper {
            var project = try package.loadProject()
            let relativePath = try importWallpaper(from: sourceURL, into: package)
            project.style.wallpaper = relativePath
            try package.writeJSON(project, to: package.projectJSON)
            return project
        }

        guard let kind = classify(url: sourceURL) else {
            throw MediaImportError.unsupportedFileType(sourceURL.lastPathComponent)
        }
        if FileManager.default.fileExists(atPath: MediaIntegrity.manifestURL(in: package).path) {
            try MediaIntegrity.verify(in: package)
        }
        var project = try package.loadProject()
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let newTrack: Track
        let importedDurationUs: Int64
        var importedMediaURL: URL?

        if role == .microphone {
            guard kind == .audio || kind == .video else {
                throw MediaImportError.unsupportedFileType(sourceURL.lastPathComponent)
            }
            let filename = "mic_import_\(shortID).wav"
            let dest = package.mediaDirectory.appendingPathComponent(filename)
            guard let audioInfo = try await MediaAudioExtractor.extractIfPresent(from: sourceURL, to: dest) else {
                throw MediaImportError.zeroDuration(sourceURL.lastPathComponent)
            }
            importedDurationUs = audioInfo.durationUs
            importedMediaURL = dest
            newTrack = Track(
                id: "t_mic",
                type: .microphone,
                device: sourceURL.lastPathComponent,
                file: "media/\(filename)",
                startOffsetUs: 0
            )
        } else {
            guard kind == .video || kind == .image else {
                throw MediaImportError.unsupportedFileType(sourceURL.lastPathComponent)
            }
            let info = try await MediaImportPlanner.copyVisualTrack(
                from: sourceURL,
                kind: kind,
                role: role,
                into: package,
                imageDurationUs: max(AppConstants.defaultImportedImageDurationUs, project.sourceDurationUs),
                uniqueSuffix: shortID
            )
            importedDurationUs = info.durationUs
            importedMediaURL = package.trackURL(info.track)
            newTrack = info.track
        }

        // 素材解码期间用户仍可能调整样式；合并到最新工程，避免导入完成时覆盖这些操作。
        project = try package.loadProject()
        project.tracks.removeAll { $0.type == newTrack.type }
        project.tracks.append(newTrack)
        if newTrack.type == .camera && project.style.portraitMode == "off" {
            project.style.portraitMode = "blur_background"
        }
        if newTrack.type == .iosScreen {
            project.style.iosBezelEnabled = true
        }

        let previousDurationUs = project.sourceDurationUs
        project.sourceDurationUs = max(
            previousDurationUs,
            newTrack.startOffsetUs + importedDurationUs
        )
        var timelineBaseProject = project
        timelineBaseProject.sourceDurationUs = previousDurationUs
        let timelineCandidate: Timeline? = project.sourceDurationUs > previousDurationUs
            ? try MediaImportTimeline.extended(
                package: package,
                project: timelineBaseProject,
                durationUs: project.sourceDurationUs
            ) : nil
        let previousProjectData = try Data(contentsOf: package.projectJSON)
        let snapshotStore = timelineCandidate.map { _ in TimelineSnapshotStore(package: package) }
        var timelineCommitted = false

        do {
            try package.writeJSON(project, to: package.projectJSON)
            if let timelineCandidate, let snapshotStore {
                try snapshotStore.commit(timelineCandidate, sourceDurationUs: project.sourceDurationUs)
                timelineCommitted = true
            }
            _ = try MediaIntegrity.recordChecksums(in: package)
        } catch {
            var rollbackFailures: [String] = []
            if timelineCommitted, let snapshotStore {
                do { _ = try snapshotStore.undo() }
                catch { rollbackFailures.append("时间线：\(error.localizedDescription)") }
            }
            do { try package.writeAtomically(previousProjectData, to: package.projectJSON) }
            catch { rollbackFailures.append("工程信息：\(error.localizedDescription)") }
            if let importedMediaURL, FileManager.default.fileExists(atPath: importedMediaURL.path) {
                do { try FileManager.default.removeItem(at: importedMediaURL) }
                catch { rollbackFailures.append("新素材：\(error.localizedDescription)") }
            }
            if !rollbackFailures.isEmpty {
                throw MediaImportError.unreadableMedia(
                    "导入失败（\(error.localizedDescription)），自动恢复也未完成：\(rollbackFailures.joined(separator: "；"))"
                )
            }
            throw error
        }
        return project
    }

}
