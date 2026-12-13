import SwiftUI

/// FocusCut App 入口：以工程库为主窗口（打开/录制/导入后进入原生三栏剪辑台），配有菜单栏录制器、标准菜单命令与设置窗。
@main
struct FocusCutApp: App {

    @State private var bridge: AppRuntimeBridge
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    init() {
        // 离线渲染截图：渲染完直接退出，不启动界面与硬件探测。
        if let directory = ShotRenderer.requestedOutputDirectory(arguments: CommandLine.arguments) {
            ShotRenderer.renderAll(to: directory)
            exit(0)
        }

        _bridge = State(initialValue: AppRuntimeBridge())
    }

    var body: some Scene {
        let tokens = DesignTokens.macNative

        // 主窗口：无工程时展示原生工程库/欢迎页，打开工程后切换为原生三栏剪辑台。
        Window("FocusCut", id: "main") {
            mainWorkspaceView
                .environment(\.designTokens, tokens)
                .onAppear {
                    wireNavigationCallbacks()
                    bridge.refreshProjectList()
                }
                .onChange(of: bridge.editorOpenRequestCount) { _, _ in
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1240, height: 800)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建录制…") {
                    bridge.refreshHardwareAndPermissions()
                    openWindow(id: "recorder")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("导入外部素材…") {
                    bridge.presentExternalImportPanel()
                }
                .keyboardShortcut("i", modifiers: [.command])

                Button("打开已有工程…") {
                    bridge.presentOpenProjectPanel()
                }
                .keyboardShortcut("o", modifiers: [.command])
            }

            CommandGroup(after: .importExport) {
                Button("导出成片…") {
                    bridge.requestExportSheet()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(bridge.editingPackage == nil)
            }

            CommandGroup(replacing: .undoRedo) {
                Button("撤销") {
                    bridge.editorModel.undo()
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(bridge.editingPackage == nil || !bridge.editorModel.canUndo)

                Button("重做") {
                    bridge.editorModel.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(bridge.editingPackage == nil || !bridge.editorModel.canRedo)
            }
        }

        Window("录制设置", id: "recorder") {
            MenuBarRecorderView(model: bridge.recorderModel)
                .environment(\.designTokens, tokens)
                .onAppear {
                    bridge.refreshHardwareAndPermissions()
                }
        }
        .defaultSize(width: tokens.metrics.menuBarWidth, height: 560)
        .windowResizability(.contentSize)

        MenuBarExtra("FocusCut", systemImage: menuBarSymbolName) {
            MenuBarExtraContent(
                bridge: bridge,
                onOpenMainWindow: {
                    bridge.refreshProjectList()
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                },
                onImportMedia: {
                    bridge.presentExternalImportPanel()
                }
            )
            .environment(\.designTokens, tokens)
            .onAppear {
                wireNavigationCallbacks()
                bridge.refreshHardwareAndPermissions()
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(
                model: bridge.llmSettingsModel,
                workspaceURL: bridge.workspaceDirectory
            )
        }
    }

    @ViewBuilder
    private var mainWorkspaceView: some View {
        if bridge.editingPackage != nil {
            EditorView(
                model: bridge.editorModel,
                exportModel: bridge.exportModel,
                onImport: bridge.attachExternalMedia,
                onBackToProjects: {
                    bridge.closeCurrentProject()
                    bridge.refreshProjectList()
                },
                onOpenSettings: {
                    openSettings()
                },
                exportRequestCount: bridge.exportSheetRequestCount,
                onDropURLs: bridge.handleDroppedURLs
            )
        } else {
            ProjectListView(model: bridge.projectListModel)
        }
    }

    private func wireNavigationCallbacks() {
        bridge.onRequestOpenEditorWindow = {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        bridge.projectListModel.onStartFirstRecording = {
            bridge.refreshHardwareAndPermissions()
            openWindow(id: "recorder")
            NSApp.activate(ignoringOtherApps: true)
        }
        bridge.projectListModel.onImportMedia = {
            bridge.presentExternalImportPanel()
        }
    }

    private var menuBarSymbolName: String {
        switch bridge.recorderModel.phase {
        case .recording: return "record.circle.fill"
        case .paused: return "pause.circle.fill"
        default: return "record.circle"
        }
    }
}

private struct MenuBarExtraContent: View {
    @Environment(\.designTokens) private var tokens
    let bridge: AppRuntimeBridge
    let onOpenMainWindow: () -> Void
    let onImportMedia: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarRecorderView(model: bridge.recorderModel)

            if !bridge.availableWindows.isEmpty && !bridge.recorderModel.phase.isActiveSession {
                windowControlsBar
            }

            Divider()

            HStack(spacing: 8) {
                Button("导入素材", systemImage: "square.and.arrow.down", action: onImportMedia)
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                Button(
                    bridge.editingPackage != nil ? "回到剪辑台" : "工程库",
                    systemImage: "macwindow",
                    action: onOpenMainWindow
                )
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, tokens.spacing.panelPadding)
            .padding(.vertical, 10)
        }
        .frame(width: tokens.metrics.menuBarWidth)
    }

    private var windowControlsBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Text("画面范围")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu(bridge.recorderModel.selectedWindowTitle ?? "主显示器全屏") {
                    Button("主显示器全屏") {
                        bridge.recorderModel.selectCaptureWindow(id: nil, title: nil)
                    }
                    Divider()
                    ForEach(bridge.availableWindows.prefix(12)) { win in
                        Button("\(win.appName) - \(win.title)") {
                            bridge.recorderModel.selectCaptureWindow(id: win.id, title: win.title)
                        }
                    }
                }
                .controlSize(.small)
            }

            HStack {
                Text("排除窗口")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu("已排除 \(bridge.recorderModel.excludedWindowIDs.count) 个") {
                    ForEach(bridge.availableWindows.prefix(12)) { win in
                        let excluded = bridge.recorderModel.excludedWindowIDs.contains(win.id)
                        Button("\(excluded ? "✓ " : "")\(win.appName) - \(win.title)") {
                            bridge.recorderModel.toggleExcludedWindow(win.id)
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, tokens.spacing.panelPadding)
        .padding(.bottom, 10)
    }
}
