import Foundation

/// 工程列表里的一项。
struct ProjectSummary: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// ISO 8601 UTC 字符串，与 `project.json` 的 `createdAt` 同格式。
    let createdAt: String
    let durationUs: Int64
    let trackCount: Int
    let state: ProjectState
    let packageURL: URL?

    init(
        id: String,
        name: String,
        createdAt: String,
        durationUs: Int64,
        trackCount: Int,
        state: ProjectState,
        packageURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.durationUs = durationUs
        self.trackCount = trackCount
        self.state = state
        self.packageURL = packageURL
    }
}

/// 工程列表的状态（ui.md §1「工程列表 / 工程库」）。
@MainActor
@Observable
final class ProjectListModel {

    private(set) var projects: [ProjectSummary]
    private(set) var errorMessage: String?
    private(set) var isImporting: Bool = false
    private(set) var importStatusText: String?

    var onOpenProject: ((ProjectSummary) -> Void)?
    var onOpenProjectFromDisk: (() -> Void)?
    var onRecoverProject: ((ProjectSummary) -> Void)?
    var onDeleteProject: ((ProjectSummary) -> Bool)?
    var onRenameProject: ((ProjectSummary, String) -> Bool)?
    var onRevealProject: ((ProjectSummary) -> Void)?
    var onStartFirstRecording: (() -> Void)?
    var onImportMedia: (() -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    init(projects: [ProjectSummary] = []) {
        self.projects = projects
    }

    var isEmpty: Bool { projects.isEmpty }

    func replaceAll(_ updated: [ProjectSummary]) {
        projects = updated
    }

    func beginImport(message: String) {
        errorMessage = nil
        isImporting = true
        importStatusText = message
    }

    func endImport() {
        isImporting = false
        importStatusText = nil
    }

    func reportError(_ message: String) {
        errorMessage = message
    }

    func clearError() {
        errorMessage = nil
    }

    func open(_ project: ProjectSummary) {
        errorMessage = nil
        onOpenProject?(project)
    }

    func recover(_ project: ProjectSummary) {
        errorMessage = nil
        onRecoverProject?(project)
    }

    func reveal(_ project: ProjectSummary) {
        onRevealProject?(project)
    }

    @discardableResult
    func rename(_ project: ProjectSummary, to newName: String) -> Bool {
        errorMessage = nil
        return onRenameProject?(project, newName) ?? false
    }

    func drop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        onDropURLs?(urls)
    }

    func remove(_ id: String) {
        errorMessage = nil
        guard let target = projects.first(where: { $0.id == id }) else { return }
        if let onDeleteProject {
            if onDeleteProject(target) {
                projects.removeAll { $0.id == id }
            }
        } else {
            projects.removeAll { $0.id == id }
        }
    }
}
