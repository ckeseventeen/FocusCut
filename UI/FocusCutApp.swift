import SwiftUI

/// FocusCut App 入口。
///
/// T-22 阶段：界面骨架只接假数据（`Fixtures`），不接采集、渲染、转写、导出。
/// 真实工程包读写由 W2 的 T-14 落地。
@main
struct FocusCutApp: App {

    private let recorderModel: RecorderModel
    private let editorModel: EditorModel
    private let exportModel: ExportModel

    init() {
        // 离线渲染截图：渲染完直接退出，不启动界面。
        if let directory = ShotRenderer.requestedOutputDirectory(arguments: CommandLine.arguments) {
            ShotRenderer.renderAll(to: directory)
            exit(0)
        }

        recorderModel = Fixtures.recorder()
        editorModel = Fixtures.editor()
        exportModel = Fixtures.export()
    }

    var body: some Scene {
        MenuBarExtra("FocusCut", systemImage: "record.circle") {
            MenuBarRecorderView(model: recorderModel)
        }
        .menuBarExtraStyle(.window)

        WindowGroup("FocusCut 剪辑台") {
            EditorView(model: editorModel, exportModel: exportModel)
        }
    }
}
