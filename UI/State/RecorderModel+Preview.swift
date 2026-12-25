import Foundation

/// 录制器的实时画面预览与初始画风推导扩展。
@MainActor
extension RecorderModel {

    var isCameraSelected: Bool {
        selectedSources.contains { $0.kind == .camera }
    }

    var isMacScreenSelected: Bool {
        selectedSources.contains { $0.kind == .macScreen }
    }

    var isIOSScreenSelected: Bool {
        selectedSources.contains { $0.kind == .iosScreen }
    }

    var isMicrophoneSelected: Bool {
        selectedSources.contains { $0.kind == .microphone }
    }

    func canSelectMode(_ mode: RecordingMode) -> Bool {
        switch mode {
        case .screen:
            return sources.contains { $0.kind.isScreenSource && $0.isSelectable }
        case .cameraOnly:
            return sources.contains { $0.kind == .camera && $0.isSelectable }
        case .audioOnly:
            return sources.contains { $0.kind == .microphone && $0.isSelectable }
        case .none:
            return true
        }
    }

    func buildInitialStyle(
        includeScreen: Bool = true,
        includeCamera: Bool,
        includeIOS: Bool,
        hideSystemCursor: Bool,
        recordKeystrokes: Bool
    ) -> Style {
        let clampedScale = min(max(previewPortraitScale, AppConstants.portraitMinScale), AppConstants.portraitMaxScale)
        let resolvedPortraitMode: String
        if !includeCamera {
            resolvedPortraitMode = PortraitModeOption.off.rawValue
        } else if !includeScreen && previewPortraitMode == PortraitModeOption.off.rawValue {
            resolvedPortraitMode = PortraitModeOption.circle.rawValue
        } else {
            resolvedPortraitMode = previewPortraitMode
        }
        return Style(
            wallpaper: previewWallpaper,
            paddingPx: 64,
            cornerRadiusPx: 20,
            portraitMode: resolvedPortraitMode,
            iosBezelEnabled: includeIOS,
            cursorEnabled: includeScreen && hideSystemCursor,
            clickEffectEnabled: includeScreen && hideSystemCursor,
            keystrokeOverlayEnabled: includeScreen && recordKeystrokes && hideSystemCursor,
            portraitCorner: previewPortraitCorner,
            portraitScale: clampedScale,
            portraitShape: previewPortraitShape,
            portraitMirrored: previewPortraitMirrored
        )
    }

    func clearLivePreviews() {
        liveScreenPreviewImage = nil
        liveCameraPreviewImage = nil
    }
}
