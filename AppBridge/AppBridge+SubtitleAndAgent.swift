import Foundation

/// 剪辑台口头禅清理桥接方法（独立文件以保持 `AppBridge+Preview.swift` 精简）。
@MainActor
extension AppRuntimeBridge {

    func runOfflineFillerCut() {
        if let pkg = editingPackage {
            do {
                let report = try RoughCutService.runOfflineFillerCut(package: pkg)
                let decoded = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
                if decoded != editorModel.timeline {
                    editorModel.replaceTimelineFromDisk(decoded)
                    schedulePreviewRender()
                }
                editorModel.reportPipelineError(report.summary)
            } catch {
                editorModel.reportPipelineError(error.localizedDescription)
            }
        } else {
            editorModel.applyFillerCutInMemory()
        }
    }
}
