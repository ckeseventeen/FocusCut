import Foundation
import AppKit
import UniformTypeIdentifiers

/// App 菜单「运行 AI 脚本演示…」桥接：复用 FocusCut.app 已有录屏与辅助功能权限，全自动录制并打开剪辑台。
@MainActor
extension AppRuntimeBridge {

    func presentAutoDemoPanel() {
        guard importTask == nil else {
            projectListModel.reportError("正在处理导入或自动演示任务，请稍候完成后再试")
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择 AI 自动演示脚本（.json）"
        panel.message = "选择 FocusCut DemoScript JSON 文件后，将自动合成旁白、录屏并生成可剪辑工程"
        panel.prompt = "开始自动演示"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let scriptURL = panel.url else { return }
        runAutoDemoScript(at: scriptURL)
    }

    func runAutoDemoScript(at scriptURL: URL) {
        guard importTask == nil else {
            projectListModel.reportError("已有任务正在执行，请稍候")
            return
        }
        let script: DemoScript
        do {
            let data = try Data(contentsOf: scriptURL)
            script = try JSONDecoder().decode(DemoScript.self, from: data)
        } catch {
            projectListModel.reportError("无法解析演示脚本 JSON：\(error.localizedDescription)")
            return
        }

        let errors = DemoScriptValidator.validate(script)
        guard errors.isEmpty else {
            projectListModel.reportError("演示脚本校验失败：\(errors.first ?? "")")
            return
        }

        let packageURL = uniqueAutoDemoPackageURL(title: script.title)
        projectListModel.beginImport(message: "正在执行 AI 自动演示「\(script.title)」…")

        importTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.importTask = nil
                self.projectListModel.endImport()
            }
            do {
                _ = try await AutoDemoOrchestrator.run(
                    script: script,
                    packageRoot: packageURL,
                    onProgress: { [weak self] message in
                        Task { @MainActor [weak self] in
                            self?.projectListModel.beginImport(message: message)
                        }
                    }
                )
                self.refreshProjectList()
                self.openProject(at: packageURL)
            } catch is CancellationError {
                return
            } catch {
                self.projectListModel.reportError("AI 自动演示失败：\(error.localizedDescription)")
            }
        }
    }

    private func uniqueAutoDemoPackageURL(title: String) -> URL {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<> "))
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let stamp = formatter.string(from: Date())
        let baseName = cleaned.isEmpty ? "\(stamp)_autodemo" : "\(stamp)_\(cleaned)"
        var url = workspaceDirectory.appendingPathComponent("\(baseName).focuscut", isDirectory: true)
        var idx = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = workspaceDirectory.appendingPathComponent("\(baseName)_\(idx).focuscut", isDirectory: true)
            idx += 1
        }
        return url
    }
}
