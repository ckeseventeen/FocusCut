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
}

/// 工程列表的状态（ui.md §1「工程列表」）。
@MainActor
@Observable
final class ProjectListModel {

    private(set) var projects: [ProjectSummary]

    init(projects: [ProjectSummary] = []) {
        self.projects = projects
    }

    var isEmpty: Bool { projects.isEmpty }

    func remove(_ id: String) {
        projects.removeAll { $0.id == id }
    }
}
