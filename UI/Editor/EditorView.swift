import SwiftUI
import UniformTypeIdentifiers

/// 剪辑台主工作区：原生标题栏工具条、可拖拽三栏分隔视图，以及预览音频联动与文件拖放。
struct EditorView: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: EditorModel
    let exportModel: ExportModel
    let onImport: (ImportedTrackRole) -> Void
    let onBackToProjects: (() -> Void)?
    let onOpenSettings: (() -> Void)?
    let exportRequestCount: Int
    let onDropURLs: (([URL]) -> Void)?

    @State private var isExportPresented = false
    @State private var isPlaying = false
    @State private var isDropTargeted = false

    init(
        model: EditorModel,
        exportModel: ExportModel,
        onImport: @escaping (ImportedTrackRole) -> Void = { _ in },
        onBackToProjects: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        exportRequestCount: Int = 0,
        onDropURLs: (([URL]) -> Void)? = nil
    ) {
        self.model = model
        self.exportModel = exportModel
        self.onImport = onImport
        self.onBackToProjects = onBackToProjects
        self.onOpenSettings = onOpenSettings
        self.exportRequestCount = exportRequestCount
        self.onDropURLs = onDropURLs
    }

    var body: some View {
        Group {
            if isOffscreenShot {
                HStack(spacing: 0) {
                    TranscriptPane(model: model, onOpenSettings: onOpenSettings)
                        .frame(width: tokens.metrics.transcriptWidth)
                    Divider()
                    previewAndTimeline
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    StylePane(model: model, onImport: onImport)
                        .frame(width: tokens.metrics.styleWidth)
                }
            } else {
                HSplitView {
                    TranscriptPane(model: model, onOpenSettings: onOpenSettings)
                        .frame(minWidth: 260, idealWidth: tokens.metrics.transcriptWidth)
                    previewAndTimeline
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    StylePane(model: model, onImport: onImport)
                        .frame(minWidth: 240, idealWidth: tokens.metrics.styleWidth)
                }
            }
        }
        .frame(
            minWidth: tokens.metrics.windowMinWidth,
            minHeight: tokens.metrics.windowMinHeight
        )
        .background(tokens.palette.windowBackground)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .modifier(FileURLDropModifier(
            isEnabled: !isOffscreenShot && onDropURLs != nil,
            isTargeted: $isDropTargeted,
            onDropProviders: handleDrop(providers:)
        ))
        .navigationTitle(model.projectTitle)
        .navigationSubtitle(model.canvasBadgeText)
        .toolbar {
            EditorToolbar(
                model: model,
                onExport: { isExportPresented = true },
                onImport: onImport,
                onBackToProjects: onBackToProjects
            )
        }
        .toolbarRole(.editor)
        .sheet(isPresented: $isExportPresented) {
            ExportPanelView(model: exportModel)
        }
        .onChange(of: exportRequestCount) { _, _ in
            isExportPresented = true
        }
        .background(playShortcut)
        .task(id: isPlaying) {
            model.onPlaybackChanged?(isPlaying, model.playheadUs)
            await runPlaybackLoop()
        }
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            isPlaying = false
            model.onPlaybackChanged?(false, model.playheadUs)
        }
        .onDisappear {
            isPlaying = false
            model.onPlaybackChanged?(false, model.playheadUs)
        }
    }

    private var previewAndTimeline: some View {
        VStack(spacing: 0) {
            PreviewCanvas(model: model, isPlaying: $isPlaying)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            TimelineBar(model: model)
                .frame(height: tokens.metrics.timelineHeight)
        }
    }

    private var playShortcut: some View {
        Button("") {
            guard !isExportPresented else { return }
            isPlaying.toggle()
        }
        .keyboardShortcut(.space, modifiers: [])
        .opacity(0)
        .allowsHitTesting(false)
    }

    private func runPlaybackLoop() async {
        guard isPlaying else { return }
        let keepSegments = model.timeline.segments.filter { $0.status == .keep && $0.range.isOrdered }
        guard let firstKeep = keepSegments.first, let lastKeep = keepSegments.last else {
            isPlaying = false
            return
        }

        if model.playheadUs >= lastKeep.sourceEndUs - 33_333 {
            model.playheadUs = firstKeep.sourceStartUs
        } else if let seg = model.timeline.segments.first(where: { $0.range.contains(model.playheadUs) }),
                  seg.status == .cut {
            if let nextKeep = keepSegments.first(where: { $0.sourceStartUs >= seg.sourceEndUs }) {
                model.playheadUs = nextKeep.sourceStartUs
            } else {
                model.playheadUs = firstKeep.sourceStartUs
            }
        }
        model.onPlaybackChanged?(true, model.playheadUs)

        let frameStepUs: Int64 = 33_333
        while isPlaying && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(33))
            guard isPlaying && !Task.isCancelled else { break }

            let nextUs = model.playheadUs + frameStepUs
            if nextUs >= lastKeep.sourceEndUs || nextUs >= model.project.sourceDurationUs {
                model.playheadUs = firstKeep.sourceStartUs
                isPlaying = false
                model.onPlaybackChanged?(false, model.playheadUs)
                break
            }

            if let segIndex = model.timeline.segments.firstIndex(where: { $0.range.contains(nextUs) }),
               model.timeline.segments[segIndex].status == .cut {
                if let nextKeep = model.timeline.segments.dropFirst(segIndex + 1).first(where: { $0.status == .keep }) {
                    model.playheadUs = nextKeep.sourceStartUs
                } else {
                    model.playheadUs = firstKeep.sourceStartUs
                    isPlaying = false
                    model.onPlaybackChanged?(false, model.playheadUs)
                    break
                }
            } else {
                model.playheadUs = nextUs
            }
            model.onAudioSync?(model.playheadUs)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let onDropURLs, !providers.isEmpty else { return false }
        let fileTypeID = UTType.fileURL.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(fileTypeID) }
        guard !matching.isEmpty else { return false }

        Task { @MainActor in
            var droppedURLs: [URL] = []
            for provider in matching {
                if let url = await Self.loadFileURL(from: provider, typeIdentifier: fileTypeID) {
                    droppedURLs.append(url)
                }
            }
            if !droppedURLs.isEmpty {
                onDropURLs(droppedURLs)
            }
        }
        return true
    }

    private static func loadFileURL(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let str = String(data: data, encoding: .utf8),
                   let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct FileURLDropModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var isTargeted: Bool
    let onDropProviders: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: onDropProviders)
        } else {
            content
        }
    }
}
