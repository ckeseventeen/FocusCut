import SwiftUI
import AppKit

/// 顶置窄幅隐身提词器控制器：
/// - 紧贴主屏顶部居中（摄像头正下方），减少视线漂移；
/// - `sharingType = .none` + 暴露 `windowID` 供 ScreenCaptureKit 排除，确保录屏绝对隐身；
/// - 支持鼠标穿透（`ignoresMouseEvents`），录制操作软件不遮挡点击。
@MainActor
final class TeleprompterHUDController {

    private var panel: NSPanel?
    private var hasPositionedOnce = false

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var windowID: UInt32? {
        guard let panel, panel.windowNumber > 0 else { return nil }
        return UInt32(panel.windowNumber)
    }

    func show(model: TeleprompterModel, onClose: @escaping () -> Void) {
        let size = clampedSize(width: model.hudWidth, height: model.hudHeight)
        if let existing = panel {
            syncInteractionMode(isClickThrough: model.isClickThroughEnabled)
            if !hasPositionedOnce {
                positionUnderTopCamera(existing, size: size)
                hasPositionedOnce = true
            }
            if !existing.isVisible {
                existing.orderFrontRegardless()
            }
            return
        }

        let newPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        newPanel.minSize = NSSize(
            width: AppConstants.prompterHUDMinWidth,
            height: AppConstants.prompterHUDMinHeight
        )
        newPanel.maxSize = NSSize(
            width: AppConstants.prompterHUDMaxWidth,
            height: AppConstants.prompterHUDMaxHeight
        )
        newPanel.isFloatingPanel = true
        newPanel.hidesOnDeactivate = false
        newPanel.level = .statusBar
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // 双重隐身第一层：系统级共享与屏幕捕获合成器不可见。
        newPanel.sharingType = .none
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = !model.isClickThroughEnabled
        newPanel.ignoresMouseEvents = model.isClickThroughEnabled
        newPanel.contentView = NSHostingView(
            rootView: TeleprompterHUDView(model: model, onClose: onClose)
                .environment(\.designTokens, DesignTokens.macNative)
        )

        positionUnderTopCamera(newPanel, size: size)
        hasPositionedOnce = true
        self.panel = newPanel
        newPanel.orderFrontRegardless()
    }

    func syncInteractionMode(isClickThrough: Bool) {
        guard let panel else { return }
        panel.ignoresMouseEvents = isClickThrough
        panel.isMovableByWindowBackground = !isClickThrough
    }

    func resizePreservingTopCenter(width: Double, height: Double) {
        guard let panel else { return }
        let targetSize = clampedSize(width: width, height: height)
        var x = panel.frame.midX - targetSize.width * 0.5
        var y = panel.frame.maxY - targetSize.height
        if let visible = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            x = min(max(visible.minX + 6, x), max(visible.minX + 6, visible.maxX - targetSize.width - 6))
            y = min(max(visible.minY + 6, y), max(visible.minY + 6, visible.maxY - targetSize.height - 6))
        }
        let targetFrame = NSRect(origin: NSPoint(x: x, y: y), size: targetSize)
        if targetFrame != panel.frame {
            panel.setFrame(targetFrame, display: true, animate: true)
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func clampedSize(width: Double, height: Double) -> NSSize {
        NSSize(
            width: min(max(width, AppConstants.prompterHUDMinWidth), AppConstants.prompterHUDMaxWidth),
            height: min(max(height, AppConstants.prompterHUDMinHeight), AppConstants.prompterHUDMaxHeight)
        )
    }

    private func positionUnderTopCamera(_ window: NSPanel, size: NSSize) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - size.width * 0.5
        let y = visible.maxY - size.height - 6
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: false)
    }
}
