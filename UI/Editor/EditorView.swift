import SwiftUI

/// 剪辑台（ui.md §1）。
///
/// 三栏 + 底部时间条；具体排布由 `DesignTokens.layout` 决定，
/// 三套方案共用同一组子视图，只换排布和数值。
struct EditorView: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: EditorModel
    @State private var exportModel: ExportModel
    @State private var isExportPresented = false

    init(model: EditorModel, exportModel: ExportModel) {
        _model = State(initialValue: model)
        _exportModel = State(initialValue: exportModel)
    }

    var body: some View {
        VStack(spacing: 0) {
            mainArea
            Rectangle()
                .fill(tokens.palette.border)
                .frame(height: 1)
            TimelineBar(model: model)
        }
        .frame(
            minWidth: tokens.metrics.windowMinWidth,
            minHeight: tokens.metrics.windowMinHeight
        )
        .background(tokens.palette.windowBackground)
        .sheet(isPresented: $isExportPresented) {
            ExportPanelView(model: exportModel)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(tokens.palette.border)
            .frame(width: 1)
    }

    private var mainArea: some View {
        GeometryReader { proxy in
            switch tokens.layout {
            case .nativeThreeColumn:
                threeColumn
            case .previewFirst:
                previewFirst(size: proxy.size)
            case .transcriptFirst:
                transcriptFirst
            }
        }
    }

    // MARK: - 方案 A

    private var threeColumn: some View {
        HStack(spacing: 0) {
            TranscriptPane(model: model)
                .frame(width: tokens.metrics.transcriptWidth)
            divider
            PreviewCanvas(model: model)
                .frame(maxWidth: .infinity)
            divider
            StylePane(model: model, onExport: { self.isExportPresented = true })
                .frame(width: tokens.metrics.styleWidth)
        }
    }

    // MARK: - 方案 B

    private func previewFirst(size: CGSize) -> some View {
        let ratio = tokens.metrics.lowerTranscriptRatio
        let transcriptWidth = size.width * ratio / (ratio + 1)

        return VStack(spacing: 0) {
            PreviewCanvas(model: model)
                .frame(height: size.height * tokens.metrics.previewHeightRatio)
            Rectangle()
                .fill(tokens.palette.border)
                .frame(height: 1)
            HStack(spacing: 0) {
                TranscriptPane(model: model)
                    .frame(width: transcriptWidth)
                divider
                StylePane(model: model, onExport: { self.isExportPresented = true })
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - 方案 C

    private var transcriptFirst: some View {
        HStack(spacing: 0) {
            TranscriptPane(model: model)
                .frame(width: tokens.metrics.transcriptWidth)
            divider
            VStack(spacing: 0) {
                PreviewCanvas(model: model)
                    .frame(maxHeight: .infinity)
                Rectangle()
                    .fill(tokens.palette.border)
                    .frame(height: 1)
                StylePane(model: model, onExport: { self.isExportPresented = true })
                    .frame(height: tokens.metrics.styleHeight)
            }
        }
    }
}
