import Foundation

/// 工程目录发现与智能导出路径路由（适配 ContentFactory 项目结构与常规目录）。
public enum WorkspaceRouting {

    public struct ProjectRecordingTarget: Equatable, Hashable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let url: URL

        public init(title: String, url: URL) {
            let standardized = url.standardizedFileURL
            self.id = standardized.path
            self.title = title
            self.url = standardized
        }
    }

    /// 扫描当前目录及上级项目集目录中的 `*/02-录制-FocusCut` 目标，按修改时间倒序返回。
    public static func discoverRecordingTargets(near workspaceURL: URL) -> [ProjectRecordingTarget] {
        let fm = FileManager.default
        let current = workspaceURL.standardizedFileURL
        var roots: [URL] = [current]
        if current.lastPathComponent == AppConstants.contentFactoryRecordingSubdir {
            let projectRoot = current.deletingLastPathComponent()
            let collectionRoot = projectRoot.deletingLastPathComponent()
            if collectionRoot.path != current.path {
                roots.append(collectionRoot)
            }
        }

        var seen: Set<String> = []
        var found: [(target: ProjectRecordingTarget, modifiedAt: Date)] = []

        for root in roots {
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                guard values?.isDirectory == true, child.pathExtension != "focuscut" else { continue }
                let candidate = child
                    .appendingPathComponent(AppConstants.contentFactoryRecordingSubdir, isDirectory: true)
                    .standardizedFileURL
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else { continue }
                guard seen.insert(candidate.path).inserted else { continue }
                let modDate = values?.contentModificationDate ?? .distantPast
                found.append((ProjectRecordingTarget(title: child.lastPathComponent, url: candidate), modDate))
            }
        }

        found.sort { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            return lhs.target.title > rhs.target.title
        }
        return found.map(\.target)
    }

    /// 用于紧凑顶栏/录制器的工程存储目录短名称。
    public static func displayLabel(for workspaceURL: URL) -> String {
        let current = workspaceURL.standardizedFileURL
        if current.lastPathComponent == AppConstants.contentFactoryRecordingSubdir {
            let projectName = current.deletingLastPathComponent().lastPathComponent
            if !projectName.isEmpty && projectName != "/" {
                return "\(projectName) / \(current.lastPathComponent)"
            }
        }
        return current.lastPathComponent.isEmpty ? current.path : current.lastPathComponent
    }

    /// 智能推导成片默认导出目录：
    /// 1. 若工程位于 `.../02-录制-FocusCut/` 且同级存在可写 `../04-导出/`，优先落入 `04-导出/`；
    /// 2. 否则复用上次选择的导出目录；
    /// 3. 否则回退到桌面目录；
    /// 4. 最后回退到工程包内 `derived/`。
    public static func resolveDefaultExportDirectory(
        for packageURL: URL,
        lastExportDirectory: URL? = nil,
        desktopDirectory: URL? = nil
    ) -> URL {
        let fm = FileManager.default
        let parent = packageURL.standardizedFileURL.deletingLastPathComponent()
        if parent.lastPathComponent == AppConstants.contentFactoryRecordingSubdir {
            let siblingExport = parent
                .deletingLastPathComponent()
                .appendingPathComponent(AppConstants.contentFactoryExportSubdir, isDirectory: true)
                .standardizedFileURL
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: siblingExport.path, isDirectory: &isDir),
               isDir.boolValue,
               fm.isWritableFile(atPath: siblingExport.path) {
                return siblingExport
            }
        }

        if let last = lastExportDirectory?.standardizedFileURL {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: last.path, isDirectory: &isDir),
               isDir.boolValue,
               fm.isWritableFile(atPath: last.path) {
                return last
            }
        }

        if let desktop = desktopDirectory?.standardizedFileURL,
           fm.isWritableFile(atPath: desktop.path) {
            return desktop
        }

        return packageURL.standardizedFileURL.appendingPathComponent("derived", isDirectory: true)
    }
}
