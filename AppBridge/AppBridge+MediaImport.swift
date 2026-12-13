import Foundation
import AppKit
import UniformTypeIdentifiers

@MainActor
extension AppRuntimeBridge {

    func presentExternalImportPanel() {
        guard importTask == nil else {
            projectListModel.reportError("正在导入素材，请稍候完成后再试")
            return
        }
        let panel = NSOpenPanel()
        panel.title = "导入素材并新建工程"
        panel.message = "支持多选：第一个视频作主画面、第二个作人像，音频作配音，图片作壁纸或静态画面"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.importContentTypes
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importMedia(urls: panel.urls)
    }

    func presentOpenProjectPanel() {
        let panel = NSOpenPanel()
        panel.title = "打开已有工程"
        panel.prompt = "打开"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = workspaceDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension == "focuscut" else {
            projectListModel.reportError("请选择扩展名为 .focuscut 的 FocusCut 工程包")
            return
        }
        openProject(at: url)
    }

    func handleDroppedURLs(_ urls: [URL]) {
        if let packageURL = urls.first(where: { $0.pathExtension == "focuscut" }) {
            openProject(at: packageURL)
            return
        }
        let mediaURLs = urls.filter { MediaImporter.classify(url: $0) != nil }
        guard !mediaURLs.isEmpty else {
            let message = "未识别到支持的视频 / 音频 / 图片文件"
            if editingPackage != nil {
                editorModel.reportPipelineError(message)
            } else {
                projectListModel.reportError(message)
            }
            return
        }
        importMedia(urls: mediaURLs)
    }

    func importMedia(urls: [URL]) {
        guard importTask == nil else {
            projectListModel.reportError("正在导入素材，请稍候完成后再试")
            return
        }
        let items = urls.map { MediaImportItem(url: $0) }
        projectListModel.beginImport(message: "正在导入 \(urls.count) 个素材文件并校验音频轨…")

        importTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.importTask = nil
                self.projectListModel.endImport()
            }
            do {
                let report = try await MediaImporter.createProject(
                    from: items,
                    in: self.workspaceDirectory
                )
                self.refreshProjectList()
                self.openProject(at: report.package.root)
            } catch is CancellationError {
                return
            } catch {
                self.projectListModel.reportError("导入素材失败：\(error.localizedDescription)")
            }
        }
    }

    func attachExternalMedia(role: ImportedTrackRole) {
        guard let package = editingPackage else {
            presentExternalImportPanel()
            return
        }
        guard importTask == nil else {
            editorModel.reportPipelineError("正在导入素材，请稍候完成后再试")
            return
        }

        if role != .wallpaper, let existingType = trackType(for: role) {
            let project: Project
            do {
                project = try package.loadProject()
            } catch {
                editorModel.reportPipelineError("无法读取当前工程，未添加素材：\(error.localizedDescription)")
                return
            }
            if project.tracks.contains(where: { $0.type == existingType }),
               !confirmTrackReplacement(role: role) {
                return
            }
        }

        let panel = NSOpenPanel()
        panel.title = role == .wallpaper ? "选择自定义壁纸" : "添加\(role.title)"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.contentTypes(for: role)
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }

        attachMedia(url: sourceURL, role: role)
    }

    func attachMedia(url sourceURL: URL, role: ImportedTrackRole) {
        guard let package = editingPackage else {
            importMedia(urls: [sourceURL])
            return
        }
        guard importTask == nil else {
            editorModel.reportPipelineError("正在导入素材，请稍候完成后再试")
            return
        }
        let savedPlayheadUs = editorModel.playheadUs
        editorModel.reportPipelineError("正在添加\(role.title)…")

        importTask = Task { [weak self] in
            guard let self else { return }
            defer { self.importTask = nil }
            do {
                _ = try await MediaImporter.attachTrack(from: sourceURL, role: role, into: package)
                self.editorModel.clearPipelineMessage()
                self.refreshProjectList()
                self.openProject(at: package.root, initialPlayheadUs: savedPlayheadUs)
            } catch is CancellationError {
                return
            } catch {
                self.editorModel.reportPipelineError("添加素材失败：\(error.localizedDescription)")
            }
        }
    }

    private static var importContentTypes: [UTType] {
        let extensions = MediaImporter.videoExtensions
            .union(MediaImporter.audioExtensions)
            .union(MediaImporter.imageExtensions)
        return extensions.compactMap { UTType(filenameExtension: $0) }
            .sorted { $0.identifier < $1.identifier }
    }

    private static func contentTypes(for role: ImportedTrackRole) -> [UTType] {
        let extensions: Set<String>
        switch role {
        case .macScreen, .iosScreen, .camera:
            extensions = MediaImporter.videoExtensions.union(MediaImporter.imageExtensions)
        case .microphone:
            extensions = MediaImporter.audioExtensions.union(MediaImporter.videoExtensions)
        case .wallpaper:
            extensions = MediaImporter.imageExtensions
        }
        return extensions.compactMap { UTType(filenameExtension: $0) }
            .sorted { $0.identifier < $1.identifier }
    }

    private func confirmTrackReplacement(role: ImportedTrackRole) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "替换现有轨道？"
        alert.informativeText = "新素材将取代工程中的\(role.title)轨道。旧素材文件会保留在工程包内。"
        alert.addButton(withTitle: "替换轨道")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func trackType(for role: ImportedTrackRole) -> TrackType? {
        switch role {
        case .macScreen: return .macScreen
        case .iosScreen: return .iosScreen
        case .camera: return .camera
        case .microphone: return .microphone
        case .wallpaper: return nil
        }
    }
}
