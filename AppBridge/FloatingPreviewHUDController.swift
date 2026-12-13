import SwiftUI
import AppKit

/// 桌面悬浮预览小窗控制器：`sharingType = .none` 确保系统录屏、截图和自身排除清单都完全看不见它。
@MainActor
final class FloatingPreviewHUDController {

    private var panel: NSPanel?
    private var hasPositionedOnce = false

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var windowID: UInt32? {
        guard let panel, panel.windowNumber > 0 else { return nil }
        return UInt32(panel.windowNumber)
    }

    func show(model: RecorderModel, onClose: @escaping () -> Void) {
        let targetSize = desiredSize(for: model.floatingPreviewMode, portraitShape: model.previewPortraitShape)
        if let existing = panel {
            existing.contentView = NSHostingView(
                rootView: LiveFloatingPreviewView(model: model, onClose: onClose)
                    .environment(\.designTokens, DesignTokens.macNative)
            )
            resizePreservingTop(existing, to: targetSize)
            if !existing.isVisible {
                existing.orderFrontRegardless()
            }
            return
        }

        let newPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: targetSize),
            styleMask: [.nonactivatingPanel, .titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newPanel.titlebarAppearsTransparent = true
        newPanel.titleVisibility = .hidden
        newPanel.isMovableByWindowBackground = true
        newPanel.isFloatingPanel = true
        newPanel.hidesOnDeactivate = false
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // 关键：强制隐藏于系统级屏幕捕获合成器，防止悬浮小窗被录进成片导致无限套娃。
        newPanel.sharingType = .none
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.standardWindowButton(.closeButton)?.isHidden = true
        newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        newPanel.standardWindowButton(.zoomButton)?.isHidden = true

        newPanel.contentView = NSHostingView(
            rootView: LiveFloatingPreviewView(model: model, onClose: onClose)
                .environment(\.designTokens, DesignTokens.macNative)
        )

        if !hasPositionedOnce, let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let origin = NSPoint(
                x: visible.maxX - targetSize.width - 28,
                y: visible.minY + 32
            )
            newPanel.setFrame(NSRect(origin: origin, size: targetSize), display: false)
            hasPositionedOnce = true
        }

        self.panel = newPanel
        newPanel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func updateLayoutIfVisible(model: RecorderModel) {
        guard let panel, panel.isVisible else { return }
        let targetSize = desiredSize(for: model.floatingPreviewMode, portraitShape: model.previewPortraitShape)
        resizePreservingTop(panel, to: targetSize)
    }

    private func desiredSize(for mode: FloatingPreviewMode, portraitShape: String) -> NSSize {
        switch mode {
        case .composite:
            return NSSize(width: 360, height: 266)
        case .portraitOnly:
            return portraitShape == PortraitShapeOption.circle.rawValue
                ? NSSize(width: 244, height: 256)
                : NSSize(width: 288, height: 256)
        }
    }

    private func resizePreservingTop(_ window: NSPanel, to target: NSSize) {
        var frame = window.frame
        let dy = target.height - frame.size.height
        frame.origin.y -= dy
        frame.size = target
        if frame != window.frame {
            window.setFrame(frame, display: true, animate: true)
        }
    }
}
