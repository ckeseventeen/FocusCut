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

    func buildInitialStyle(
        includeCamera: Bool,
        includeIOS: Bool,
        hideSystemCursor: Bool,
        recordKeystrokes: Bool
    ) -> Style {
        let clampedScale = min(max(previewPortraitScale, AppConstants.portraitMinScale), AppConstants.portraitMaxScale)
        let resolvedPortraitMode = includeCamera ? previewPortraitMode : PortraitModeOption.off.rawValue
        return Style(
            wallpaper: previewWallpaper,
            paddingPx: 64,
            cornerRadiusPx: 20,
            portraitMode: resolvedPortraitMode,
            iosBezelEnabled: includeIOS,
            cursorEnabled: hideSystemCursor,
            clickEffectEnabled: hideSystemCursor,
            keystrokeOverlayEnabled: recordKeystrokes && hideSystemCursor,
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
