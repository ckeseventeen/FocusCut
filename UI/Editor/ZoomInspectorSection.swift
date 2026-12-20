import SwiftUI

/// 右侧样式栏里的「画面缩放」分组：对选中（或播放头所在）的缩放块做缩小、放大、预设倍数、设焦点与删除。
///
/// 每次点击只调用一次模型写入，因此每次调整只留一个撤销快照。
struct ZoomInspectorSection: View {

    let model: EditorModel

    var body: some View {
        Section("画面缩放") {
            if let zoom = model.activeZoom {
                editor(for: zoom)
            } else {
                Text(model.timeline.zooms.isEmpty
                     ? "还没有缩放。在底部「缩放」轨点 + 新增。"
                     : "在底部「缩放」轨点选一个缩放块，或把播放头移进缩放块。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func editor(for zoom: Zoom) -> some View {
        let canZoomOut = zoom.scale > AppConstants.zoomManualMinScale + 0.001
        let canZoomIn = zoom.scale < AppConstants.zoomMaxScale - 0.001

        LabeledContent("倍数", value: String(format: "%.1f×", zoom.scale))

        HStack(spacing: 8) {
            Button {
                model.selectedZoomID = zoom.id
                model.stepZoomScale(id: zoom.id, direction: -1)
            } label: {
                Label("缩小", systemImage: "minus.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!canZoomOut)
            .help("缩小画面缩放倍数")

            Button {
                model.selectedZoomID = zoom.id
                model.stepZoomScale(id: zoom.id, direction: 1)
            } label: {
                Label("放大", systemImage: "plus.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!canZoomIn)
            .help("放大画面缩放倍数")
        }
        .controlSize(.regular)

        Picker("预设", selection: Binding(
            get: { presetSelection(for: zoom.scale) },
            set: { value in
                guard value > 0 else { return }
                model.selectedZoomID = zoom.id
                model.setZoomScale(id: zoom.id, scale: value)
            }
        )) {
            if presetSelection(for: zoom.scale) == 0 {
                Text("自定义").tag(0.0)
            }
            ForEach(AppConstants.zoomScalePresets, id: \.self) { preset in
                Text(String(format: "%.1f×", preset)).tag(preset)
            }
        }

        HStack(spacing: 8) {
            Button("点击画面设焦点", systemImage: "scope") {
                model.selectedZoomID = zoom.id
                model.playheadUs = zoom.sourceStartUs
                model.isPickingZoomTarget = true
            }
            Spacer(minLength: 0)
            Button("删除", systemImage: "trash", role: .destructive) {
                model.deleteZoom(id: zoom.id)
            }
            .help("删除这个缩放，画面恢复原大小")
        }
    }

    /// 当前倍数等于某个预设时返回该预设，否则返回 0（显示「自定义」）。
    private func presetSelection(for scale: Double) -> Double {
        AppConstants.zoomScalePresets.first(where: { abs($0 - scale) < 0.05 }) ?? 0
    }
}
