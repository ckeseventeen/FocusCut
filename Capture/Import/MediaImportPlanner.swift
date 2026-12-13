import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 外部素材角色解析、视觉轨道复制和工程包命名规则。
enum MediaImportPlanner {

    struct ResolvedItem {
        let url: URL
        let kind: ImportedMediaKind
        let role: ImportedTrackRole
    }

    struct CopiedVisualTrack {
        let track: Track
        let durationUs: Int64
        let width: Int
        let height: Int
        let fps: Int
    }

    static func resolveRoles(for items: [MediaImportItem]) throws -> [ResolvedItem] {
        let classified = try items.map { item -> (URL, ImportedMediaKind, ImportedTrackRole?) in
            guard let kind = MediaImporter.classify(url: item.url) else {
                throw MediaImportError.unsupportedFileType(item.url.lastPathComponent)
            }
            return (item.url, kind, item.role)
        }
        let hasVisualOrAudio = classified.contains { $0.1 != .image }
        let reservedRoles = Set(classified.compactMap { $0.2 })
        var assignedRoles = Set<ImportedTrackRole>()
        var resolved: [ResolvedItem] = []

        for item in classified {
            let (url, kind, explicitRole) = item
            let role: ImportedTrackRole
            if let explicitRole {
                role = explicitRole
            } else {
                switch kind {
                case .video:
                    let occupied = reservedRoles.union(assignedRoles)
                    guard let availableRole = [ImportedTrackRole.macScreen, .camera, .iosScreen]
                        .first(where: { !occupied.contains($0) }) else {
                        throw MediaImportError.duplicateTrackRole("视频画面")
                    }
                    role = availableRole
                case .audio:
                    role = .microphone
                case .image:
                    let occupied = reservedRoles.union(assignedRoles)
                    role = (!hasVisualOrAudio && !occupied.contains(.macScreen)) ? .macScreen : .wallpaper
                }
            }

            let isCompatible: Bool = switch kind {
            case .video: role != .wallpaper
            case .audio: role == .microphone
            case .image: role != .microphone
            }
            guard isCompatible else {
                throw MediaImportError.unsupportedFileType("\(url.lastPathComponent) 与所选轨道角色不匹配")
            }
            guard assignedRoles.insert(role).inserted else {
                throw MediaImportError.duplicateTrackRole(role.title)
            }
            resolved.append(ResolvedItem(url: url, kind: kind, role: role))
        }
        return resolved
    }

    static func copyVisualTrack(
        from sourceURL: URL,
        kind: ImportedMediaKind,
        role: ImportedTrackRole,
        into package: ProjectPackage,
        imageDurationUs: Int64,
        uniqueSuffix: String? = nil
    ) async throws -> CopiedVisualTrack {
        let ext = sourceURL.pathExtension.lowercased()
        let (prefix, id, type): (String, String, TrackType) = switch role {
        case .macScreen: ("mac_screen", "t_mac", .macScreen)
        case .iosScreen: ("ios_screen", "t_ios", .iosScreen)
        case .camera: ("camera", "t_cam", .camera)
        case .microphone, .wallpaper:
            throw MediaImportError.unsupportedFileType(sourceURL.lastPathComponent)
        }
        let filename = uniqueSuffix.map { "\(prefix)_import_\($0).\(ext)" } ?? "\(prefix).\(ext)"
        let destination = package.mediaDirectory.appendingPathComponent(filename)

        let durationUs: Int64
        let width: Int
        let height: Int
        let fps: Int
        if kind == .image {
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw MediaImportError.unreadableMedia(sourceURL.lastPathComponent)
            }
            durationUs = max(1_000_000, imageDurationUs)
            width = image.width
            height = image.height
            fps = 30
        } else {
            let asset = AVURLAsset(url: sourceURL)
            let rawDuration = try await asset.load(.duration)
            durationUs = CMTimeConvertScale(rawDuration, timescale: 1_000_000, method: .default).value
            guard durationUs > 0 else { throw MediaImportError.zeroDuration(sourceURL.lastPathComponent) }
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let videoTrack = tracks.first else {
                throw MediaImportError.unreadableMedia("\(sourceURL.lastPathComponent) 不包含视频画面轨道")
            }
            let natural = try await videoTrack.load(.naturalSize)
            let transform = try await videoTrack.load(.preferredTransform)
            let size = natural.applying(transform)
            width = max(2, Int(abs(size.width).rounded()))
            height = max(2, Int(abs(size.height).rounded()))
            let nominal = try await videoTrack.load(.nominalFrameRate)
            fps = nominal > 1 ? Int(nominal.rounded()) : AppConstants.defaultFrameRate
        }

        do { try FileManager.default.copyItem(at: sourceURL, to: destination) }
        catch { throw MediaImportError.fileCopyFailed(error.localizedDescription) }
        let track = Track(
            id: id,
            type: type,
            device: role == .macScreen ? nil : sourceURL.lastPathComponent,
            file: "media/\(filename)",
            startOffsetUs: 0
        )
        return CopiedVisualTrack(track: track, durationUs: durationUs, width: width, height: height, fps: fps)
    }

    static func sanitizedProjectName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = trimmed.components(separatedBy: invalid).joined(separator: "_")
        return cleaned.isEmpty ? "导入素材" : cleaned
    }

    static func uniquePackageURL(baseName: String, in directory: URL) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let prefix = formatter.string(from: Date())
        let manager = FileManager.default
        var candidate = directory.appendingPathComponent("\(prefix)_\(baseName).focuscut", isDirectory: true)
        var suffix = 2
        while manager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(prefix)_\(baseName)_\(suffix).focuscut", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    static func normalizedEven(_ value: Int) -> Int { value - (value % 2) }
}
