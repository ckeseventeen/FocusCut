import SwiftUI
import AppKit

/// 离线渲染界面截图。
///
/// 本环境的 `screencapture` 拿不到显示（`could not create image from display`），
/// 所以截图走 `ImageRenderer`：不依赖屏幕录制权限，也不需要窗口服务器。
///
/// 用法：`FocusCut --render-shots <输出目录>`，渲染完直接退出，不启动界面。
@MainActor
enum ShotRenderer {

    /// 一张截图。
    struct Shot {
        /// 文件名（不含方案前缀）。
        let name: String
        /// 页面名，写进 docs/ui-refs/README.md。
        let page: String
        let size: CGSize
        let view: AnyView
    }

    /// 解析 `--render-shots <目录>`；没有这个参数时返回 nil。
    static func requestedOutputDirectory(arguments: [String]) -> URL? {
        guard let index = arguments.firstIndex(of: "--render-shots"),
              arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: arguments[index + 1])
    }

    /// 渲染原生 macOS 界面的全部截图。失败时退出码非 0。
    static func renderAll(to directory: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            print("FAIL: 无法创建输出目录 \(directory.path)：\(error)")
            exit(1)
        }

        var written = 0
        for tokens in DesignTokens.all {
            for shot in shots(for: tokens) {
                let view = shot.view
                    .environment(\.designTokens, tokens)
                    .environment(\.isOffscreenShot, true)
                    .frame(width: shot.size.width, height: shot.size.height, alignment: .top)
                    .background(tokens.palette.windowBackground)

                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image)
                        .representation(using: .png, properties: [:]) else {
                    print("FAIL: \(tokens.id)-\(shot.name) 渲染失败")
                    exit(1)
                }

                let url = directory.appendingPathComponent("\(tokens.id)-\(shot.name).png")
                do {
                    try data.write(to: url)
                } catch {
                    print("FAIL: 写入 \(url.path) 失败：\(error)")
                    exit(1)
                }
                written += 1
                print("ok: \(url.lastPathComponent) \(image.width)x\(image.height)")
            }
        }
        print("共渲染 \(written) 张")
    }

    /// 一套方案下的全部截图：6 个页面 + 各页面的状态变体。
    static func shots(for tokens: DesignTokens) -> [Shot] {
        let menuBarSize = CGSize(width: tokens.metrics.menuBarWidth, height: 620)
        let editorSize = CGSize(
            width: tokens.metrics.windowMinWidth,
            height: tokens.metrics.windowMinHeight
        )
        let exportSize = CGSize(width: tokens.metrics.exportWidth, height: 420)
        let projectListSize = CGSize(width: tokens.metrics.projectListWidth, height: 500)

        return [
            Shot(name: "01-menubar-recorder", page: "菜单栏录制器（待命）", size: menuBarSize,
                 view: AnyView(MenuBarRecorderView(model: Fixtures.recorder()))),
            Shot(name: "02-menubar-empty", page: "菜单栏录制器（空状态）", size: menuBarSize,
                 view: AnyView(MenuBarRecorderView(model: Fixtures.recorder(allSelected: false)))),
            Shot(name: "03-menubar-permission", page: "菜单栏录制器（未授权）", size: menuBarSize,
                 view: AnyView(MenuBarRecorderView(model: Fixtures.recorder(denied: [.microphone])))),
            Shot(name: "04-menubar-blocked-disk", page: "菜单栏录制器（出错：磁盘不足）", size: menuBarSize,
                 view: AnyView(MenuBarRecorderView(model: Fixtures.recorderBlockedByDisk()))),
            Shot(name: "05-recording-indicator", page: "录制中指示", size: CGSize(width: tokens.metrics.menuBarWidth, height: 300),
                 view: AnyView(MenuBarRecorderView(model: Fixtures.recorderRecording()))),

            Shot(name: "06-editor-ready", page: "剪辑台", size: editorSize,
                 view: AnyView(EditorView(model: Fixtures.editor(), exportModel: Fixtures.export()))),
            Shot(name: "07-editor-empty", page: "剪辑台（空状态）", size: editorSize,
                 view: AnyView(EditorView(
                    model: Fixtures.editor(loadState: .empty),
                    exportModel: Fixtures.export()
                 ))),
            Shot(name: "08-editor-transcribing", page: "剪辑台（加载中）", size: editorSize,
                 view: AnyView(EditorView(
                    model: Fixtures.editor(loadState: .transcribing(doneUs: 7_400_000, totalUs: 20_000_000)),
                    exportModel: Fixtures.export()
                 ))),
            Shot(name: "09-editor-edl-rejected", page: "剪辑台（出错：EDL 校验失败）", size: editorSize,
                 view: AnyView(EditorView(
                    model: Fixtures.editorWithRejectedEdit(),
                    exportModel: Fixtures.export()
                 ))),

            Shot(name: "10-export-ready", page: "导出面板", size: exportSize,
                 view: AnyView(ExportPanelView(model: Fixtures.export()))),
            Shot(name: "11-export-running", page: "导出面板（加载中）", size: exportSize,
                 view: AnyView(ExportPanelView(model: Fixtures.exportRunning()))),
            Shot(name: "12-export-failed", page: "导出面板（出错）", size: exportSize,
                 view: AnyView(ExportPanelView(model: Fixtures.exportFailed()))),

            Shot(name: "13-project-list", page: "工程列表", size: projectListSize,
                 view: AnyView(ProjectListView(model: Fixtures.projectList()))),
            Shot(name: "14-project-list-empty", page: "工程列表（空状态）", size: projectListSize,
                 view: AnyView(ProjectListView(model: Fixtures.emptyProjectList())))
        ]
    }
}
