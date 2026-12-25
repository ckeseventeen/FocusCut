import SwiftUI

/// 剪辑台的标准 macOS 标题栏工具条。
struct EditorToolbar: ToolbarContent {

    let model: EditorModel
    let onExport: () -> Void
    let onImport: (ImportedTrackRole) -> Void
    var onBackToProjects: (() -> Void)? = nil
    var onOpenProposals: (() -> Void)? = nil
    var pendingProposalCount: Int = 0

    var body: some ToolbarContent {
        if let onBackToProjects {
            ToolbarItem(placement: .navigation) {
                Button("工程库", systemImage: "chevron.left", action: onBackToProjects)
                    .help("返回工程列表")
            }
        }

        ToolbarItemGroup(placement: .automatic) {
            Button("撤销", systemImage: "arrow.uturn.backward") {
                model.undo()
            }
            .disabled(!model.canUndo)
            .help("撤销 (⌘Z)")

            Button("重做", systemImage: "arrow.uturn.forward") {
                model.redo()
            }
            .disabled(!model.canRedo)
            .help("重做 (⇧⌘Z)")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Menu("添加素材", systemImage: "plus") {
                ForEach(ImportedTrackRole.allCases) { role in
                    Button(role.title, systemImage: role.systemImage) {
                        onImport(role)
                    }
                }
            }
            .help("向当前工程添加或替换视频 / 音频 / 壁纸素材")

            if let onOpenProposals {
                Button(
                    pendingProposalCount > 0 ? "AI 提案 (\(pendingProposalCount))" : "AI 提案",
                    systemImage: "checklist",
                    action: onOpenProposals
                )
                .help("审阅并勾选应用 Agent / scan-pii 生成的剪辑与打码提案")
            }

            if model.loadState == .ready {
                Button("AI 粗剪", systemImage: "sparkles") {
                    model.requestLLMRoughCutConsent()
                }
                .help("使用云端大模型分析文稿；发送前会再次确认")
            }

            Button("导出", systemImage: "square.and.arrow.up", action: onExport)
                .buttonStyle(.borderedProminent)
                .help("导出成片 (⇧⌘E)")
        }
    }
}
